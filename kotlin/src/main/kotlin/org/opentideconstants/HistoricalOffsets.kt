package org.opentideconstants

/** Pure reader helpers; reference selection and ordinary-path precedence belong to the caller. */
internal object HistoricalOffsets {
    internal class Selection(val offsets: JsonValue.Object, val reference: JsonValue.Object)

    private fun JsonValue.text(): String? = (this as? JsonValue.Text)?.value
    private fun JsonValue.number(): Double? = when (this) {
        is JsonValue.Integer -> value.toDouble()
        is JsonValue.Number -> value.takeIf { it.isFinite() }
        else -> null
    }
    private fun JsonValue.has(key: String): Boolean = (this as? JsonValue.Object)?.values?.containsKey(key) == true
    private fun JsonValue.items(): List<JsonValue> = (this as? JsonValue.Array)?.values ?: emptyList()
    private fun JsonValue.nonemptyText(): Boolean = text()?.isNotBlank() == true
    private fun JsonValue.digest(): Boolean = text()?.matches(Regex("[a-f0-9]{64}")) == true
    private fun JsonValue.hashes(): Boolean = this is JsonValue.Array && values.isNotEmpty() &&
        values.all { it.digest() } && values.map { it.text() }.distinct().size == values.size

    private fun same(left: JsonValue, right: JsonValue): Boolean = when {
        left === right -> true
        left is JsonValue.Object && right is JsonValue.Object -> left.values.keys == right.values.keys &&
            left.values.all { (key, value) -> same(value, right[key]) }
        left is JsonValue.Array && right is JsonValue.Array -> left.values.size == right.values.size &&
            left.values.zip(right.values).all { (a, b) -> same(a, b) }
        left is JsonValue.Text && right is JsonValue.Text -> left.value == right.value
        left is JsonValue.Bool && right is JsonValue.Bool -> left.value == right.value
        left.number() != null && right.number() != null -> left.number() == right.number()
        else -> false
    }

    /** Validate the own historical record before applying policy or inspecting its reference. */
    fun validate(offsets: JsonValue) {
        if (offsets === JsonValue.Null) return
        val d = offsets.objectValue()
        val textFields = listOf("reference_station_id", "height_adjusted_type", "licence_id", "offset_id", "source", "source_type", "source_version", "source_record_id", "qc_status")
        for (key in textFields) if (d[key] !== JsonValue.Null && d[key] !is JsonValue.Text) invalid(key)
        for (key in listOf("time_offset_high_min", "time_offset_low_min", "height_offset_high", "height_offset_low")) {
            if (d[key] !== JsonValue.Null && d[key].number() == null) invalid(key)
        }
        for (key in listOf("fallback", "vintage", "provenance")) {
            if (d[key] !== JsonValue.Null && d[key] !is JsonValue.Object) invalid(key)
        }
        if (d["qc_flags"] !== JsonValue.Null && d["qc_flags"] !is JsonValue.Array) invalid("qc_flags")
        val flags = d["qc_flags"].items()
        if (flags.any { it !is JsonValue.Object }) invalid("qc_flags")
        val marked = d.has("offset_id") || d["fallback"]["reason"].text() == "historical_offsets" ||
            flags.any { it["flag"].text() == "fallback:historical_offsets" }
        if (!marked) {
            for (flag in flags) {
                for (key in listOf("flag", "reason")) {
                    if (flag[key] !== JsonValue.Null && flag[key] !is JsonValue.Text) invalid("qc_flags.$key")
                }
                val values = flag["values"].nullable()?.objectValue()?.values
                if (values?.values?.any { it !== JsonValue.Null && it.number() == null } == true) invalid("qc_flags.values")
            }
            return
        }
        val atlantic = d["offset_id"].text() == "noaa-2020-atlantic-table2-2513"
        demand(atlantic || d["offset_id"].text() == "noaa-2020-pacific-table2-517", "offset_id")
        val book = if (atlantic) "atlantic" else "pacific"
        val row = if (atlantic) 2513 else 517
        val reference = if (atlantic) "OTC-a6c00a3f" else "OTC-ee4593cd"
        val expected = linkedMapOf(
            "source" to "noaa", "source_type" to "official", "source_version" to "annual-tide-tables-2020",
            "source_record_id" to "annual-tide-tables-2020/$book/Table2/$row", "qc_status" to "flagged",
            "reference_station_id" to reference, "height_adjusted_type" to if (atlantic) "R" else "A"
        )
        for ((key, value) in expected) demand(d[key].text() == value, key)
        val numbers = linkedMapOf(
            "time_offset_high_min" to if (atlantic) 4.0 else -35.0,
            "time_offset_low_min" to if (atlantic) 15.0 else -31.0,
            "height_offset_high" to if (atlantic) 0.84 else -0.06096,
            "height_offset_low" to if (atlantic) 1.0 else 0.0
        )
        for ((key, value) in numbers) demand(d[key].number() == value, key)
        demand(d["licence_id"].nonemptyText(), "licence_id")
        demand(flags.size == 1 && flags[0]["flag"].text() == "fallback:historical_offsets" &&
            (!flags[0].has("reason") || flags[0]["reason"].nonemptyText()), "qc_flags")
        val fallback = d["fallback"]
        demand(fallback["reason"].text() == "historical_offsets" &&
            listOf("basis", "otc_finding").all { !fallback.has(it) || fallback[it].nonemptyText() } &&
            !fallback.has("preferred_set_id"), "fallback")
        val datum = JsonParser.parse("""{"zero":"chart_datum","chart_datum":"mllw","named":{"mllw":0},"basis":{"mllw":{"kind":"published","method":"source","source_name":"MLLW"}}}""")
        demand(same(d["datum"], datum), "datum")
        val vintage = d["vintage"]
        demand(vintage["publication_year"].number() == 2020.0 && vintage["source_lifecycle"].text() == "retired" &&
            vintage["current_validity"].text() == "unestablished" && vintage["current_accuracy"].text() == "unverified", "vintage")
        val removals = if (atlantic) listOf("2026-02-18T14:09:46" to "Lockwoods Folly Inlet (r)") else
            listOf("2026-02-18T14:09:50" to "San Francisco Bar (r)", "2026-07-06T11:17:37" to "San Francisco Bar")
        val removalRows = JsonValue.Array(removals.map { (time, name) ->
            JsonValue.Object(linkedMapOf(
                "source_clock_timestamp" to JsonValue.Text(time), "name" to JsonValue.Text(name),
                "operation" to JsonValue.Text("Removed"), "source_timezone" to JsonValue.Null,
                "evidence_sha256" to JsonValue.Text("c100d0fbc5482ec24f5c99d912be73306bd2dea079690f08edc5f58a821bcd61")
            ))
        })
        demand(same(vintage["removal_events"], removalRows), "removal_events")
        val equivalence = vintage["reference_2020_equivalence"].text()
        demand(equivalence in listOf("not_checked", "matched_at_publisher_precision", "disagrees"), "equivalence")
        demand(if (equivalence == "not_checked") !vintage.has("reference_2020_equivalence_sha256") else
            vintage["reference_2020_equivalence_sha256"].digest(), "equivalence digest")
        val provenance = d["provenance"]
        demand(provenance["source_manifest_sha256"].text() == "667eec5b3fd25f99d46f24864766726094961d7db5fa104ca12450f3ecd0fdf7" &&
            provenance["book"].text() == book && provenance["annual_table_row"].number() == row.toDouble() &&
            provenance["printed_page"].number() == (if (atlantic) 345.0 else 284.0) &&
            provenance["pdf_page"].number() == (if (atlantic) 351.0 else 302.0), "source binding")
        val rawRow = if (atlantic)
            "  2513     Lockwoods Folly Inlet . . . . . . . . . . . . . . . . . . . . . . .         33° 55'     78° 14'     +0 04      +0 15     *0.84     *1.00    4.2    4.8     2.3"
        else
            "   517     San Francisco Bar . . . . . . . . . . . . . . . . . . . . . . . . .         37° 46'     122° 38'     -0 35       -0 31      -0.2        0.0    3.9    5.6     3.0"
        demand(provenance["raw_row_text"].text() == rawRow && provenance["input_sha256"].hashes() &&
            (!provenance.has("acceptance_report_sha256") || provenance["acceptance_report_sha256"].digest()), "source hashes/row")
        val crosswalk = provenance["id_crosswalk"]
        demand(crosswalk["legacy_id"].text() == (if (atlantic) "TEC2869" else "TWC0509") &&
            crosswalk["status"].text() == "inferred" && (crosswalk["modern_alias_verified"] as? JsonValue.Bool)?.value == false &&
            crosswalk["evidence_sha256"].hashes(), "crosswalk")
        val binding = provenance["reference_binding"]
        demand(binding["noaa_id"].text() == (if (atlantic) "8661070" else "9414290") &&
            binding["station_id"].text() == reference && binding["mapping_status"].text() == "primary_name_position" &&
            binding["evidence_sha256"].hashes(), "reference binding")
        val rawValues = provenance["raw_values_json"].text() ?: invalid("raw_values_json")
        val parsed = try { JsonParser.parse(rawValues) } catch (_: IllegalArgumentException) { invalid("raw_values_json") }
        demand(parsed is JsonValue.Object, "raw_values_json")
    }

    private fun demand(condition: Boolean, field: String) {
        if (!condition) invalid(field)
    }

    private fun invalid(field: String): Nothing = throw InvalidReleaseException("invalid historical $field")

    /** Does not find a replacement reference, validate astronomy tables, or compute predictions. */
    fun eligible(
        offsets: JsonValue,
        policy: String,
        licences: Map<String, Licence>,
        conventions: Map<String, Convention>,
        selectedReference: JsonValue.Object?,
        betterPath: Boolean,
        explicit: Boolean = false,
        commercialOnly: Boolean = false
    ): Boolean {
        if (policy !in listOf("fallback", "exclude")) throw InvalidArgumentException("invalid historical offset policy")
        validate(offsets)
        if (offsets["offset_id"].text() == null) return false
        val ownId = offsets["licence_id"].requiredText()
        val ownLicence = licences[ownId]
        if (ownLicence == null || ownLicence.licenceId != ownId) throw InvalidReleaseException("historical own licence does not resolve")
        if (policy == "exclude" || (!explicit && betterPath)) return false
        val reference = selectedReference ?: return false
        val binding = offsets["provenance"]["reference_binding"]
        if (reference["set_id"].text()?.startsWith(offsets["reference_station_id"].requiredText() + "/") != true ||
            reference["source"].text() != "noaa" || reference["source_record_id"].text() != binding["noaa_id"].text() ||
            reference["quantity"].text() != "water_level" || reference["qc_status"].text() != "ok" ||
            reference["fallback"] !== JsonValue.Null) return false
        val referenceId = reference["licence_id"].text()
        val referenceLicence = licences[referenceId]
        if (referenceLicence == null || referenceLicence.licenceId != referenceId) throw InvalidReleaseException("historical reference licence does not resolve")
        if (commercialOnly && (!ownLicence.commercialUse || !referenceLicence.commercialUse)) return false
        val convention = conventions[reference["convention_id"].text()] ?: return false
        if (convention.conventionId != reference["convention_id"].text() || convention.v0Model != "schureman_tcd" ||
            convention.nodalHandling != NodalHandling.F_U_AT_PREDICTION) return false
        val datum = reference["datum"]
        return datum["chart_datum"].text() == "mllw" && datum["msl_offset_m"].number() != null &&
            datum["named"]["mllw"].number() == 0.0 && datum["basis"]["mllw"]["kind"].text() == "published"
    }

    fun requireEligible(
        offsets: JsonValue,
        policy: String,
        licences: Map<String, Licence>,
        conventions: Map<String, Convention>,
        selectedReference: JsonValue.Object?,
        betterPath: Boolean,
        explicit: Boolean = false,
        commercialOnly: Boolean = false
    ): Selection {
        if (!eligible(offsets, policy, licences, conventions, selectedReference, betterPath, explicit, commercialOnly)) {
            throw NoConstantsException("historical offsets are ineligible",
                immutableMap(mapOf("policy" to policy, "selection" to if (explicit) "explicit" else "auto")))
        }
        return Selection(offsets.objectValue(), checkNotNull(selectedReference))
    }

    /** Materialize validated original or alternative offsets without changing source order or values. */
    fun materialize(offsets: JsonValue, stationId: String? = null, offsetId: String? = null): SubordinateOffsets {
        validate(offsets)
        val d = offsets.objectValue()
        val reference = d["reference_station_id"].text() ?: ""
        val routingId = offsetId ?: d["offset_id"].text() ?: stationId?.takeIf { reference.isNotEmpty() }
            ?.let { "$it/subordinate-offsets/$reference" }
        val flags = immutableList(d["qc_flags"].items().map { flag ->
            QcFlag(flag["flag"].text()?.let { name -> QcFlagName.entries.firstOrNull { it.value == name } ?: QcFlagName.OTHER },
                flag["reason"].text(), flag["values"].nullable())
        })
        val fallback = d["fallback"].nullable()?.let { f ->
            Fallback(FallbackReason.entries.firstOrNull { it.value == f["reason"].text() } ?: FallbackReason.OTHER,
                f["basis"].text() ?: "", f["otc_finding"].text() ?: "", f["preferred_set_id"].text(), f)
        }
        val vintage = if (!d.has("offset_id")) null else d["vintage"].nullable()?.let { v ->
            HistoricalOffsetVintage(v["publication_year"].number() ?: Double.NaN, v["source_lifecycle"].text() ?: "",
                v["removal_events"], v["current_validity"].text() ?: "", v["current_accuracy"].text() ?: "",
                v["reference_2020_equivalence"].text() ?: "", v["reference_2020_equivalence_sha256"].text())
        }
        val provenance = if (!d.has("offset_id")) null else d["provenance"].nullable()?.let { p ->
            HistoricalOffsetProvenance(p["source_manifest_sha256"].text() ?: "",
                immutableList(p["input_sha256"].items().map { it.requiredText() }), p["book"].text() ?: "",
                p["annual_table_row"].number() ?: Double.NaN, p["printed_page"].number() ?: Double.NaN,
                p["pdf_page"].number() ?: Double.NaN, p["raw_row_text"].text() ?: "", p["raw_values_json"].text() ?: "",
                p["id_crosswalk"], p["reference_binding"], p["acceptance_report_sha256"].text() ?: "")
        }
        return SubordinateOffsets(reference, d["time_offset_high_min"].number(), d["time_offset_low_min"].number(),
            d["height_offset_high"].number(), d["height_offset_low"].number(),
            HeightAdjustedType.entries.firstOrNull { it.value == d["height_adjusted_type"].text() } ?: HeightAdjustedType.OTHER,
            d["licence_id"].text(), routingId, d["source"].text(),
            d["source_type"].text()?.let { name -> SourceType.entries.firstOrNull { it.value == name } ?: SourceType.OTHER },
            d["source_version"].text(), d["source_record_id"].text(),
            d["qc_status"].text()?.let { name -> QcStatus.entries.firstOrNull { it.value == name } ?: QcStatus.OTHER },
            flags, fallback, vintage, provenance)
    }
}
