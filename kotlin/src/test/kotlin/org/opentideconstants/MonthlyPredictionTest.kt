package org.opentideconstants

import java.io.File
import java.security.MessageDigest
import java.time.Instant
import kotlin.math.abs

/** Synthetic retained-month example; none of these datum values are source observations. */
fun main() {
    val root = JsonParser.parse(File("../conformance/fixtures/predict/OTC_20991231.7.json").readText()).objectValue()
    val stations = root["stations"].arrayValue()
    val original = stations.first { it["station_id"].optionalText() == "OTC-P-0001" }.objectValue()
    val model = original["constant_sets"].arrayValue().first { it["source"].optionalText() == "gesla-fit" }
    val stationId = original["station_id"].requiredText()
    val modelId = model["set_id"].requiredText()
    val sourceId = model["source_record_id"]
    val sourceVersion = model["source_version"]
    val window = JsonValue.Object(mapOf("start" to JsonValue.Text("2020-01-01"), "end" to JsonValue.Text("2020-01-31")))
    val member = JsonValue.Text("a".repeat(64))
    val fit = JsonValue.Text("b".repeat(64))
    val binding = JsonValue.Object(mapOf("station_id" to JsonValue.Text(stationId), "set_id" to JsonValue.Text(modelId),
        "source_record_id" to sourceId, "time_base" to model["time_base"], "fit_segment" to model["fit_segment"],
        "original_zero" to JsonValue.Object(mapOf("zero" to JsonValue.Null, "zero_name" to JsonValue.Null, "msl_offset_m" to JsonValue.Null)),
        "member_sha256" to member, "fit_sha256" to fit))
    val candidate = JsonValue.Object(mapOf("kind" to JsonValue.Text("observed"), "method" to JsonValue.Text("monthly_tabulation"),
        "units" to JsonValue.Text("m"), "frame" to JsonValue.Object(mapOf("kind" to JsonValue.Text("gauge_zero"))),
        "set_id" to JsonValue.Text(modelId), "source_record_id" to sourceId, "input_binding" to binding, "window" to window,
        "basis" to JsonValue.Object(mapOf("counted_months" to JsonValue.Array(listOf(JsonValue.Text("2020-01"))))),
        "values" to JsonValue.Object(mapOf("msl" to JsonValue.Number(1.0), "mhhw" to JsonValue.Number(1.5)))))
    val source = JsonValue.Object(mapOf("source" to JsonValue.Text("gesla"), "source_record_id" to sourceId,
        "source_version" to sourceVersion, "source_model" to model["source_model"], "role" to JsonValue.Text("gauge_station"),
        "disposition" to JsonValue.Text("retained"), "licence_id" to model["licence_id"],
        "provenance" to JsonValue.Object(mapOf("input_sha256" to JsonValue.Array(listOf(member)), "inventory_sha256" to fit)),
        "published_set_ids" to JsonValue.Array(listOf(JsonValue.Text(modelId))), "retained_datums" to JsonValue.Array(listOf(candidate))))
    val identity = JsonValue.Object(mapOf("set_id" to JsonValue.Text(modelId), "window" to window, "source" to source["source"],
        "source_record_id" to sourceId, "source_version" to sourceVersion, "source_model" to source["source_model"],
        "member_sha256" to member, "fit_sha256" to fit))
    val digest = MessageDigest.getInstance("SHA-256").digest(CacheJson.encode(identity)).joinToString("") { "%02x".format(it) }
    val offsetId = "$stationId/observed-monthly/$digest"
    val station = JsonValue.Object(original.values + ("source_records" to JsonValue.Array(listOf(source))))
    val document = JsonValue.Object(root.values + ("stations" to JsonValue.Array(stations.map { if (it === original) station else it })))
    val release = Reader.materialize(document, emptyList(), "fallback")
    try {
        val time = listOf(Instant.parse("2020-01-01T00:00:00Z"))
        val baseline = release.heightsAt(stationId, time, setId = modelId)
        val monthly = release.heightsAt(stationId, time, datum = "mhhw", offsetId = offsetId)
        check(abs(monthly.items.single().heightM - baseline.items.single().heightM + 0.5) < 1e-10)
        check(monthly.offsetId == offsetId && monthly.datumKind == "observed" && monthly.sourceNote?.contains("never default") == true)
        println("PASS synthetic explicit monthly datum, value and provenance")
    } finally {
        release.close()
    }
}
