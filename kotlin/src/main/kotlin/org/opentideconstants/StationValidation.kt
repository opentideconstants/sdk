package org.opentideconstants

import java.time.LocalDateTime
import java.time.DateTimeException

/** Semantic validation of a source station before indexing or returning its body. */
internal object StationValidation {
    private val station = fields("name country timezone type recommended_set_id status:T constant_sets validation source_records subordinate_offset_alternatives:L subordinate_offsets prediction_profiles:O current_offsets:A recommended_is_fallback:B")
    private val offset = fields("reference_station_id licence_id height_adjusted_type offset_id source source_type source_version source_record_id qc_status:T time_offset_high_min time_offset_low_min height_offset_high height_offset_low:N qc_flags:L fallback vintage provenance:O")
    private val set = fields("set_id source source_type quantity source_record_id source_version convention_id licence_id qc_status:T constituents dropped_constituents qc_flags:L record_span datum time_base provenance fallback:O current_bins:A")
    private val source = fields("source source_version source_record_id role disposition detail licence_id upstream_licence_id:T published_set_ids:S provenance original_metadata original_harmonics:O")
    private val sourceProvenance = fields("input_sha256:S inventory_sha256:T")
    private val harmonic = fields("format amplitude_unit amplitude_unit_basis phase_unit phase_convention amplitude_uncertainty_unit amplitude_uncertainty_unit_basis:T columns:S rows:A annotations:L")
    private val validation = fields("set_id reference_source reference_station window:T reference_distance_km time_mae_min time_p95_min time_bias_min height_mae_m range_error_m:N missed_events extra_events:I previous_release:O")
    private val fallback = fields("reason basis otc_finding preferred_set_id:T")
    private val datum = fields("msl_offset_m:N named:O")
    private val qc = fields("flag reason:T values:O")
    private val constituent = fields("name source_name doodson kept_reason:T speed_deg_per_hour amplitude_m phase_deg amp_uncertainty_m phase_uncertainty_deg:N")
    private val timeBase = fields("code reason declared published decided_in decided_build_commit:T correction:O months_dropped:S evidence:L")
    private val provenance = fields("adapter_version carried_from_release selection_reason:T input_sha256:S decision:O")
    private val evidence = fields("comparator_kind comparator_id detail:T distance_km lag_min:N")

    private fun fields(spec: String): Map<String, Char> {
        val result = linkedMapOf<String, Char>()
        val pending = mutableListOf<String>()
        for (token in spec.split(' ')) {
            val parts = token.split(':')
            pending.add(parts[0])
            if (parts.size == 2) {
                pending.forEach { result[it] = parts[1].single() }
                pending.clear()
            }
        }
        check(pending.isEmpty())
        return result
    }
    private fun text(v: JsonValue): String? = (v as? JsonValue.Text)?.value
    private fun number(v: JsonValue): Double? = when (v) {
        is JsonValue.Integer -> v.value.toDouble()
        is JsonValue.Number -> v.value.takeIf { it.isFinite() }
        else -> null
    }
    private fun rows(v: JsonValue): List<JsonValue> = (v as? JsonValue.Array)?.values ?: emptyList()
    private fun obj(v: JsonValue): Map<String, JsonValue> = (v as? JsonValue.Object)?.values ?: emptyMap()
    private fun fail(message: String): Nothing = throw InvalidReleaseException(message)
    private fun typed(value: JsonValue, types: Map<String, Char>, label: String) {
        if (value !is JsonValue.Object) fail("$label: not object")
        for ((key, type) in types) {
            val v = value[key]
            if (v === JsonValue.Null) continue
            val valid = when (type) {
                'T' -> v is JsonValue.Text
                'N' -> number(v) != null
                'I' -> v is JsonValue.Integer
                'B' -> v is JsonValue.Bool
                'O' -> v is JsonValue.Object
                'L' -> v is JsonValue.Array && v.values.all { it is JsonValue.Object }
                'S' -> v is JsonValue.Array && v.values.all { it is JsonValue.Text }
                else -> v is JsonValue.Array
            }
            if (!valid) fail("$label: $key wrong type")
        }
    }
    private fun qcValues(value: JsonValue) {
        if (obj(value).values.any { it !== JsonValue.Null && number(it) == null }) fail("qc value nonnumeric")
    }
    private fun offsetMetadata(value: JsonValue) {
        typed(value, offset, "offsets")
        typed(value, fields("datum:O"), "offsets")
        val d = value["datum"]
        if (d !== JsonValue.Null) {
            typed(d, datum, "offset datum")
            typed(d, fields("basis:O zero zero_name chart_datum:T"), "offset datum")
            if (obj(d["named"]).values.any { number(it) == null }) fail("offset datum named value nonnumeric")
            for (basis in obj(d["basis"]).values) if (basis !== JsonValue.Null) typed(basis, fields("kind method:T uncertainty_m:N flags:S"), "offset datum basis")
        }
        for (flag in rows(value["qc_flags"])) { typed(flag, qc, "offset qc flag"); qcValues(flag["values"]) }
        if (value["fallback"] !== JsonValue.Null) typed(value["fallback"], fallback, "offset fallback")
    }
    private fun nativeModels(row: JsonValue.Object): Map<String, JsonValue> {
        val models = linkedMapOf<String, JsonValue>()
        val original = row["subordinate_offsets"]
        if (original !== JsonValue.Null) {
            HistoricalOffsets.validate(original)
            val id = text(original["offset_id"]) ?: text(original["reference_station_id"])?.takeIf { it.isNotEmpty() }?.let { "${text(row["station_id"])}/subordinate-offsets/$it" }
            if (id != null) models[id] = original
        }
        if (!row.values.containsKey("subordinate_offset_alternatives")) return models
        val alternatives = row["subordinate_offset_alternatives"] as? JsonValue.Array ?: fail("subordinate_offset_alternatives must be nonempty")
        if (alternatives.values.isEmpty()) fail("subordinate_offset_alternatives must be nonempty")
        val ids = rows(row["constant_sets"]).mapNotNull { text(it["set_id"]) }.toSet()
        for (wrapper in alternatives.values) {
            val id = text(wrapper["offset_id"])
            if (wrapper !is JsonValue.Object || wrapper.values.keys != setOf("offset_id", "offsets") || id.isNullOrEmpty() || id in models || id in ids) fail("invalid or duplicate offset alternative identity")
            val body = wrapper["offsets"]
            HistoricalOffsets.validate(body)
            if (text(body["reference_station_id"]).isNullOrEmpty() || text(body["height_adjusted_type"]) !in listOf("R", "A") || !((offset.keys + "datum").containsAll(obj(body).keys))) fail("invalid offset alternative body")
            offsetMetadata(body)
            models[id] = body
        }
        return models
    }
    private fun profiles(row: JsonValue.Object, models: Map<String, JsonValue>) {
        if (!row.values.containsKey("prediction_profiles")) return
        val profiles = row["prediction_profiles"]
        if (profiles !is JsonValue.Object || profiles.values.keys != setOf("observed-best", "official")) fail("invalid prediction_profiles")
        val ids = rows(row["constant_sets"]).mapNotNull { text(it["set_id"]) }.toSet()
        for ((name, binding) in profiles.values) {
            val keys = obj(binding).keys
            val key = if ("offset_id" in keys) "offset_id" else "set_id"
            val id = text(binding[key])
            if (binding !is JsonValue.Object || keys - "selection_evidence" != setOf(key, "selection_status") || id.isNullOrEmpty() || if (key == "offset_id") id !in models else id !in ids) fail("invalid prediction profile binding")
            if (text(binding["selection_status"]) == "measured") {
                if ("selection_evidence" in keys && text(binding["selection_evidence"]).isNullOrEmpty()) fail("measured profile needs selection_evidence")
            } else if (text(binding["selection_status"]) != "unmeasured" || binding["selection_evidence"] !== JsonValue.Null) fail("invalid selection status or evidence")
            if (name == "observed-best" && key == "set_id" && id != text(row["recommended_set_id"])) fail("observed-best differs from recommended_set_id")
        }
    }
    fun validate(row: JsonValue.Object, metadata: JsonValue.Object) {
        if (text(row["station_id"]) == null) fail("station_id missing")
        val status = row["status"]
        if (status !== JsonValue.Null && status !is JsonValue.Text) fail("invalid station status")
        if ((text(status) ?: "active") != "active") return
        val conventions = rows(metadata["conventions"]).mapNotNull { text(it["convention_id"]) }.toSet()
        val licences = rows(metadata["licences"]).mapNotNull { text(it["licence_id"]) }.toSet()
        typed(row, station, "station")
        val models = nativeModels(row)
        profiles(row, models)
        for (offsets in models.values) {
            offsetMetadata(offsets)
            text(offsets["licence_id"])?.let { if (it !in licences) fail("offset licence unresolved") }
        }
        val lat = number(row["lat"]); val lon = number(row["lon"])
        if (lat == null || lon == null || kotlin.math.abs(lat) > 90 || kotlin.math.abs(lon) > 180) fail("station id or coordinates invalid")
        if (row.values.containsKey("source_records") && rows(row["source_records"]).isEmpty()) fail("source_records must be nonempty")
        for (src in rows(row["source_records"])) {
            typed(src, source, "source record")
            if (listOf("source", "source_version", "source_record_id", "role", "disposition").any { text(src[it]).isNullOrEmpty() } || "licence_id" !in obj(src) || src["published_set_ids"] !is JsonValue.Array || src["provenance"] !is JsonValue.Object) fail("source record required fields")
            if ("detail" in obj(src) && text(src["detail"]).isNullOrEmpty()) fail("source record detail must be nonempty")
            typed(src["provenance"], sourceProvenance, "source provenance")
            if (src["provenance"]["input_sha256"] !is JsonValue.Array || text(src["provenance"]["inventory_sha256"]) == null) fail("source provenance missing hashes")
            if ("original_metadata" in obj(src) && src["original_metadata"] !is JsonValue.Object) fail("source metadata not object")
            val h = src["original_harmonics"]
            if (h !== JsonValue.Null) {
                typed(h, harmonic, "original harmonics")
                if ("rows" in obj(h) && rows(h["rows"]).any { it !is JsonValue.Array || it.values.any { cell -> cell !is JsonValue.Text } }) fail("original rows must be strings")
                for (a in rows(h["annotations"])) typed(a, fields("row:I reason detail:T"), "annotation")
            }
            for (key in listOf("licence_id", "upstream_licence_id")) text(src[key])?.let { if (it !in licences) fail("source licence unresolved") }
        }
        for (v in rows(row["validation"])) typed(v, validation, "validation")
        val ids = mutableSetOf<String>()
        for (cs in rows(row["constant_sets"])) {
            typed(cs, set, "constant set")
            val id = text(cs["set_id"]) ?: fail("set identity/reference unresolved")
            if (text(cs["convention_id"]) !in conventions || text(cs["licence_id"]) !in licences) fail("set identity/reference unresolved")
            ids.add(id)
            for ((key, table) in listOf("record_span" to fields("good_samples:I"), "datum" to datum, "time_base" to timeBase, "provenance" to provenance, "fallback" to fallback)) if (cs[key] !== JsonValue.Null) typed(cs[key], table, key)
            val build = cs["provenance"]["build"]
            if (build is JsonValue.Object) typed(build, fields("build_commit run_id:T tool_versions:O"), "provenance build")
            if (obj(build["tool_versions"]).values.any { it !is JsonValue.Text }) fail("tool_versions value nonstring")
            val tb = cs["time_base"]
            if (tb["correction"] !== JsonValue.Null) typed(tb["correction"], fields("from to:T"), "time_base correction")
            for (item in rows(tb["evidence"])) typed(item, evidence, "time_base evidence")
            for ((key, table) in listOf("constituents" to constituent, "qc_flags" to qc, "dropped_constituents" to fields("name dropped_reason detail:T"))) for (item in rows(cs[key])) typed(item, table, key)
            val names = rows(cs["constituents"]).mapNotNull { text(it["name"]) }
            if (names.size != rows(cs["constituents"]).size || names.distinct().size != names.size) fail("constituent names absent/duplicate")
            if (obj(cs["datum"]["named"]).values.any { number(it) == null }) fail("datum value nonnumeric")
            for (item in rows(cs["qc_flags"])) qcValues(item["values"])
            for (key in listOf("start", "end")) validateTime(text(cs["record_span"][key]))
            if (text(cs["fallback"]["reason"]) == "historical_offsets" || rows(cs["qc_flags"]).any { text(it["flag"]) == "fallback:historical_offsets" }) fail("historical label belongs to offsets")
        }
        text(row["recommended_set_id"])?.let { if (it !in ids) fail("recommended set unresolved") }
        val aliases = row["aliases"]
        if (aliases !== JsonValue.Null && aliases !is JsonValue.Object) fail("malformed aliases")
        if (obj(aliases).values.any { it !is JsonValue.Text && (it !is JsonValue.Array || it.values.any { v -> v !is JsonValue.Text }) }) fail("malformed aliases")
        if (row["subordinate_offsets"] !== JsonValue.Null) {
            HistoricalOffsets.validate(row["subordinate_offsets"])
            text(row["subordinate_offsets"]["licence_id"])?.let { if (it !in licences) fail("offset licence unresolved") }
        }
    }
    private fun validateTime(value: String?) {
        if (value == null) return
        val match = Regex("([0-9]{4})-([0-9]{2})-([0-9]{2})[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\\.[0-9]+)?([Zz]|[+-][0-9]{2}:?[0-9]{2})?").matchEntire(value) ?: fail("not ISO8601: $value")
        val parts = (1..6).map { match.groupValues[it].toInt() }
        if (parts[0] == 0) fail("invalid calendar time: $value")
        val date = try { LocalDateTime.of(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]) } catch (_: DateTimeException) { fail("invalid calendar: $value") }
        val zone = match.groupValues[8]
        if (zone.startsWith('+') || zone.startsWith('-')) {
            val digits = zone.drop(1).replace(":", "")
            val hours = digits.take(2).toInt(); val minutes = digits.takeLast(2).toInt()
            if (hours >= 24 || minutes >= 60) fail("invalid offset")
            val seconds = (hours * 60L + minutes) * 60 * if (zone.startsWith('+')) 1 else -1
            if (date.minusSeconds(seconds).year !in 1..9999) fail("time out of range: $value")
        }
    }
}
