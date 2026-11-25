package org.opentideconstants

import java.security.MessageDigest
import java.time.LocalDate
import java.time.format.DateTimeParseException

/** Explicit, source-bound observed-month datum profiles; never used as a default. */
internal object MonthlyPrediction {
    data class Binding(val model: ConstantSet, val source: JsonValue, val datum: JsonValue.Object, val note: String, val offsetId: String)

    fun select(station: Station, offsetId: String): Binding? {
        fun text(value: JsonValue) = (value as? JsonValue.Text)?.value
        fun same(left: JsonValue, right: JsonValue) = CacheJson.encode(left).contentEquals(CacheJson.encode(right))
        fun hash(value: JsonValue) = text(value)?.matches(Regex("[0-9a-f]{64}")) == true
        val matches = mutableListOf<Pair<JsonValue, Binding>>()
        for (source in station.raw["source_records"].optionalArray()) {
            val modelSource = when (text(source["source"])) { "ticon" -> "ticon-4"; "gesla" -> "gesla-fit"; else -> continue }
            for (candidate in source["retained_datums"].optionalArray()) {
                val modelId = text(candidate["set_id"]) ?: continue
                val model = station.constantSet(modelId) ?: continue
                val raw = model.raw
                val binding = candidate["input_binding"]
                if (text(candidate["kind"]) != "observed" || text(candidate["method"]) != "monthly_tabulation" ||
                    text(candidate["units"]) != "m" || candidate["uncertainty_m"] !== JsonValue.Null ||
                    text(candidate["frame"]["kind"]) != "gauge_zero" || model.source != modelSource || model.quantity != Quantity.WATER_LEVEL ||
                    source["published_set_ids"].optionalArray().none { text(it) == modelId } ||
                    listOf("source_record_id", "source_version", "source_model").any { !same(source[it], raw[it]) } ||
                    !same(candidate["source_record_id"], source["source_record_id"]) || text(binding["station_id"]) != station.stationId ||
                    text(binding["set_id"]) != modelId || !same(binding["source_record_id"], source["source_record_id"]) ||
                    !same(binding["time_base"], raw["time_base"]) || !same(binding["fit_segment"], raw["fit_segment"])) continue
                val original = binding["original_zero"] as? JsonValue.Object ?: continue
                if (listOf("zero", "zero_name", "msl_offset_m").any { !original.values.containsKey(it) || original[it] !== JsonValue.Null } ||
                    listOf("member_sha256", "fit_sha256").any { !hash(binding[it]) }) continue
                val window = candidate["window"]
                val start = try { LocalDate.parse(text(window["start"]) ?: continue) } catch (_: DateTimeParseException) { continue }
                val end = try { LocalDate.parse(text(window["end"]) ?: continue) } catch (_: DateTimeParseException) { continue }
                if (start.dayOfMonth != 1 || end != start.withDayOfMonth(start.lengthOfMonth()) ||
                    candidate["basis"]["counted_months"].optionalArray().mapNotNull(::text) != listOf(start.toString().substring(0, 7))) continue
                val mean = candidate["values"]["msl"].optionalNumber() ?: continue
                if (!mean.isFinite()) continue
                val identity = linkedMapOf<String, JsonValue>("set_id" to JsonValue.Text(modelId), "window" to window)
                for (key in listOf("source", "source_record_id", "source_version", "source_model")) identity[key] = source[key]
                for (key in listOf("member_sha256", "fit_sha256")) identity[key] = binding[key]
                val digest = MessageDigest.getInstance("SHA-256").digest(CacheJson.encode(JsonValue.Object(identity))).joinToString("") { "%02x".format(it) }
                if ("${station.stationId}/observed-monthly/$digest" != offsetId) continue
                val flags = listOf("low", "model mean = this window’s MSL; window $start to $end disclosed; not a tidal-epoch datum",
                    "never default; explicit offset_id only", "offset_id $offsetId", "source member SHA256 ${text(binding["member_sha256"])}",
                    "source fit SHA256 ${text(binding["fit_sha256"])}") + candidate["reliability"]["limitations"].optionalArray().mapNotNull(::text)
                val provenance = JsonValue.Object(mapOf("kind" to JsonValue.Text("observed"), "method" to JsonValue.Text("monthly_observed_msl_binding"),
                    "uncertainty_m" to JsonValue.Null, "flags" to JsonValue.Array(flags.map { JsonValue.Text(it) }),
                    "_retained" to JsonValue.Bool(true), "_retained_mean" to JsonValue.Bool(true)))
                val named = mutableMapOf<String, JsonValue>()
                for ((key, value) in (candidate["values"] as? JsonValue.Object)?.values.orEmpty()) {
                    if (key in setOf("mn", "gt", "dhq", "dlq", "hwi", "lwi")) continue
                    val number = when (value) { is JsonValue.Integer -> value.value.toDouble(); is JsonValue.Number -> value.value; else -> continue }
                    if (number.isFinite()) named[key] = JsonValue.Number(number - mean)
                }
                val datum = JsonValue.Object(mapOf("zero" to JsonValue.Text("harmonic_mean"), "named" to JsonValue.Object(named),
                    "basis" to JsonValue.Object(named.mapValues { provenance })))
                val note = (listOf("Retained datum method: monthly_observed_msl_binding") + flags).joinToString("; ")
                matches.add(candidate to Binding(model, source, datum, note, offsetId))
            }
        }
        if (matches.isEmpty() || matches.any { !same(it.first, matches.first().first) }) return null
        return matches.first().second
    }
}
