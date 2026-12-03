package org.opentideconstants

/** Applies discovery policy to indexed station paths, using source records when summaries omit policy fields. */
internal class DiscoveryEligibility(
    entries: List<IndexEntry>,
    private val licences: Map<String, Licence>,
    private val conventions: Map<String, Convention>,
    private val historicalPolicy: String,
    private val commercialOnly: Boolean,
    private val commercialBasis: String,
    private val freshSummaries: Boolean = false,
    private val stationDocument: (String) -> JsonValue?
) {
    /** Reads station records ahead of stationDocument, in a batch; the release's source sets it. */
    internal var prefetchDocuments: (Collection<String>) -> Unit = {}
    private val byId = entries.associateBy { it.id }
    private val hydrated = mutableMapOf<String, IndexEntry>()

    private fun text(value: JsonValue): String? = (value as? JsonValue.Text)?.value
    private fun values(value: JsonValue): List<JsonValue> = (value as? JsonValue.Array)?.values ?: emptyList()
    private fun full(entry: IndexEntry): IndexEntry {
        if (freshSummaries) return entry
        return hydrated.getOrPut(entry.id) {
            val summary = entry.summary
            val missing = listOf("subordinate_offsets", "current_offsets", "subordinate_offset_alternatives", "prediction_profiles")
                .any { it !in summary.values } || entry.sets.any {
                    val fields = it.objectValue().values
                    "fallback" !in fields || "current_bins" !in fields
                }
            if (!missing) entry else {
                val document = stationDocument(entry.id)?.objectValue()
                    ?: throw InvalidReleaseException("missing station data for ${entry.id}")
                val projected = Index.project(document, entry.offset, entry.length) { it }
                IndexEntry(JsonValue.Object(projected.values + ("kind" to summary["kind"])), entry.offset, entry.length)
            }
        }
    }

    /** The stations whose summaries an entry's policy reads: its reference, its alternatives' references and the
     * references of its current offsets. */
    private fun references(entry: IndexEntry): List<String> =
        listOfNotNull(text(entry.summary["reference_station_id"])) +
            values(entry.summary["subordinate_offset_alternatives"]).mapNotNull { text(it["offsets"]["reference_station_id"]) } +
            values(entry.summary["current_offsets"]).mapNotNull { text(it["reference_station_id"]) }

    /** Reads ahead, in a batch, the station records that eligible and station materialization need for these entries:
     * their own records and their references' records. Best effort; eligible raises any error. */
    fun prepare(entries: List<IndexEntry>) {
        val active = entries.filter { it.status == "active" }
        if (active.isEmpty()) return
        prefetchDocuments((active.map { it.id } + active.flatMap(::references)).distinct())
        if (freshSummaries) return
        // References that only a station record names (alternatives) become known once the entry is complete.
        val more = active.flatMap { entry -> runCatching { references(full(entry)) }.getOrDefault(emptyList()) }.distinct()
        if (more.isNotEmpty()) prefetchDocuments(more)
    }

    private fun allowed(path: JsonValue, flagged: Boolean, fallback: Boolean, offsetLicence: String? = null): Boolean {
        val status = text(path["qc_status"])
        if (status != "ok" && status != "flagged") return false
        if (path["fallback"] !== JsonValue.Null) {
            if (!fallback) return false
        } else if (status != "ok" && !flagged) return false
        if (offsetLicence != null && offsetLicence !in licences) return false
        if (!commercialOnly) return true
        if (commercialBasis == "strict" && text(path["fallback"]["reason"]) == "licence_reading") return false
        return listOfNotNull(text(path["licence_id"]), offsetLicence).all { licences[it]?.commercialUse == true }
    }

    internal fun recommended(entry: IndexEntry): String? {
        val id = text(entry.summary["recommended_set_id"]) ?: return null
        val selected = entry.sets.firstOrNull { text(it["set_id"]) == id } ?: return null
        if (!commercialOnly || licences[text(selected["licence_id"])]?.commercialUse == true) return id
        val quantity = text(selected["quantity"]) ?: return null
        for (status in listOf("ok", "flagged")) {
            entry.sets.firstOrNull { text(it["qc_status"]) == status && text(it["quantity"]) == quantity &&
                licences[text(it["licence_id"])]?.commercialUse == true }?.let { return text(it["set_id"]) }
        }
        return null
    }

    private fun paths(entry: IndexEntry, flagged: Boolean, fallback: Boolean, historical: Boolean = true): List<JsonValue> {
        val result = entry.sets.filter { allowed(it, flagged, fallback) }.toMutableList()
        val own = entry.summary["subordinate_offsets"]
        if (text(own["offset_id"]) != null) {
            if (historical && historicalEligible(entry)) {
                result.add(JsonValue.Object(own.objectValue().values + ("quantity" to JsonValue.Text("water_level"))))
            }
        } else {
            val reference = byId[text(entry.summary["reference_station_id"])]?.let(::full)
            val selected = reference?.sets?.firstOrNull { text(it["source"]) == "noaa" &&
                text(it["qc_status"]) in listOf("ok", "flagged") && text(it["quantity"]) == "water_level" }
            if (selected != null && allowed(selected, flagged, fallback, text(entry.summary["offsets_licence_id"]))) result.add(selected)
        }
        for (wrapper in values(entry.summary["subordinate_offset_alternatives"])) {
            val offset = wrapper["offsets"]
            val fields = offset.objectValue().values
            val policy = if ("qc_status" in fields) offset else JsonValue.Object(fields + ("qc_status" to JsonValue.Text("ok")))
            val reference = byId[text(offset["reference_station_id"])]?.let(::full)
            val selected = reference?.sets?.firstOrNull { text(it["source"]) == "noaa" &&
                text(it["qc_status"]) in listOf("ok", "flagged") && text(it["quantity"]) == "water_level" }
            if (!allowed(policy, flagged, fallback) || selected == null ||
                !allowed(selected, flagged, fallback, text(offset["licence_id"]))) continue
            val source = text(offset["source"])?.takeIf { it.isNotEmpty() } ?: text(selected["source"])
            val sourceType = text(offset["source_type"])?.takeIf { it.isNotEmpty() } ?: text(selected["source_type"])
            val fieldsOut = selected.objectValue().values.toMutableMap()
            if (source != null) fieldsOut["source"] = JsonValue.Text(source)
            if (sourceType != null) fieldsOut["source_type"] = JsonValue.Text(sourceType)
            result.add(JsonValue.Object(fieldsOut))
        }
        for (offset in values(entry.summary["current_offsets"])) {
            val bin = (offset["bin"] as? JsonValue.Integer)?.value ?: continue
            val referenceBin = (offset["reference_bin"] as? JsonValue.Integer)?.value ?: continue
            if (bin !in 1..9007199254740991L || referenceBin !in 1..9007199254740991L) continue
            val reference = byId[text(offset["reference_station_id"])]?.let(::full) ?: continue
            val selected = reference.sets.firstOrNull { text(it["qc_status"]) in listOf("ok", "flagged") &&
                text(it["quantity"]) == "current" && values(it["current_bins"]).any { v -> (v as? JsonValue.Integer)?.value == referenceBin } } ?: continue
            if (allowed(selected, flagged, fallback, text(offset["licence_id"]))) result.add(selected)
        }
        return result
    }

    private fun historicalEligible(entry: IndexEntry): Boolean {
        val reference = byId[text(entry.summary["reference_station_id"])]?.let(::full) ?: return false
        val selected = reference.sets.firstOrNull { text(it["source"]) == "noaa" &&
            text(it["quantity"]) == "water_level" && text(it["qc_status"]) in listOf("ok", "flagged") } ?: return false
        val selectedId = text(selected["set_id"]) ?: return false
        val document = stationDocument(reference.id)?.objectValue() ?: return false
        val fullSet = values(document["constant_sets"]).firstOrNull { text(it["set_id"]) == selectedId } as? JsonValue.Object
        val recommended = recommended(entry)
        val better = entry.sets.any { text(it["set_id"]) == recommended && text(it["qc_status"]) in listOf("ok", "flagged") } ||
            paths(entry, false, false, historical = false).isNotEmpty()
        return HistoricalOffsets.eligible(entry.summary["subordinate_offsets"], historicalPolicy, licences, conventions,
            fullSet, better, commercialOnly = commercialOnly)
    }

    fun eligible(entry: IndexEntry, country: String? = null, type: String? = null, kind: String? = null,
        source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Boolean {
        if (entry.status != "active") return false
        val row = full(entry)
        val stationType = text(row.summary["type"]).let { value -> StationType.entries.firstOrNull { it.value == value }?.value ?: "other" }
        if (country != null && text(row.summary["country"]) != country || type != null && stationType != type ||
            kind != null && text(row.summary["kind"]) != kind) return false
        return paths(row, includeFlagged, includeFallback).any { path ->
            val pathType = text(path["source_type"]).let { value -> SourceType.entries.firstOrNull { it.value == value }?.value ?: "other" }
            (source == null || text(path["source"]) == source) && (sourceType == null || pathType == sourceType)
        }
    }
}
