package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

private fun subordinateNumber(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected number")
}

fun main() = runBlocking {
    val root = File("../conformance")
    OpenTideConstants.open(file = File(root, "fixtures/predict/OTC_20991231.7.jsonl").path).use { client ->
        val release = client.release
        val cases = JsonParser.parse(File(root, "cases/predict-subordinate.json").readText())["cases"].arrayValue()
        val ids = setOf("tide-ratio", "tide-additive", "tide-missing-offsets", "tide-order-swap", "tide-fractional-offset",
            "current", "current-null-adjustment", "event-datum", "folded-ratio", "folded-additive", "folded-extremes", "folded-new-year")
        var checked = 0
        var itemsChecked = 0
        for (case in cases) {
            if (case["id"].requiredText().substringAfter('/') !in ids) continue
            val step = case["steps"].arrayValue().first()
            val args = step["args"]
            val station = release.requireStation(args["station_id"].requiredText())
            val operation = step["op"].requiredText()

            val start = Instant.parse(args["start"].requiredText())
            val stop = Instant.parse(args["stop"].requiredText())
            val prediction = step["expect"]["prediction"]
            val expected = prediction["items"].arrayValue()
            when (operation) {
                "extremes" -> {
                    val actual = release.extremes(station, start, stop, datum = args["datum"].optionalText())
                    check(actual.method?.value == prediction["method"].optionalText())
                    check(actual.referenceStationId == prediction["reference_station_id"].optionalText())
                    check(actual.datumName == prediction["datum_name"].optionalText())
                    check(actual.datumKind == prediction["datum_kind"].optionalText())
                    check(actual.items.size == expected.size) { "count ${case["id"].requiredText()}" }
                    actual.items.zip(expected).forEach { (item, row) ->
                        check(item.time == Instant.parse(row["time"].requiredText())) { "time ${case["id"].requiredText()}" }
                        check(item.type.value == row["type"].requiredText())
                        check(abs(item.heightM - subordinateNumber(row["height_m"])) < 1e-5)
                        itemsChecked++
                    }
                }
                "heights" -> {
                    val actual = release.heights(station, start, stop, datum = args["datum"].optionalText())
                    check(actual.method?.value == prediction["method"].optionalText())
                    check(actual.referenceStationId == prediction["reference_station_id"].optionalText())
                    check(actual.datumName == prediction["datum_name"].optionalText())
                    check(actual.datumKind == prediction["datum_kind"].optionalText())
                    check(actual.items.size == expected.size)
                    actual.items.zip(expected).forEach { (item, row) ->
                        check(item.time == Instant.parse(row["time"].requiredText()))
                        check(abs(item.heightM - subordinateNumber(row["height_m"])) < 1e-9)
                        itemsChecked++
                    }
                }
                "current_events" -> {
                    val actual = release.currentEvents(station, start, stop, binNumber = (args["bin_number"] as? JsonValue.Integer)?.value)
                    check(actual.method?.value == prediction["method"].optionalText())
                    check(actual.referenceStationId == prediction["reference_station_id"].optionalText())
                    check(actual.omittedEventTypes?.map { it.value } == prediction["omitted_event_types"].arrayValue().map { it.requiredText() })
                    check(actual.items.size == expected.size) { "current count ${case["id"].requiredText()}" }
                    actual.items.zip(expected).forEach { (item, row) ->
                        check(item.time == Instant.parse(row["time"].requiredText())) { "current time ${case["id"].requiredText()}" }
                        check(item.type.value == row["type"].requiredText())
                        check(abs(item.velocityMs - subordinateNumber(row["velocity_ms"])) < 1e-5)
                        check(item.directionDeg == row["direction_deg"].optionalNumber())
                        itemsChecked++
                    }
                }
                else -> error("unexpected operation $operation")
            }
            checked++
        }
        check(checked == ids.size)
        println("PASS $checked public subordinate fixture cases, $itemsChecked prediction values")
    }
}
