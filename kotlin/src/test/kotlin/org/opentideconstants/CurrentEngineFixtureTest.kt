package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

private fun currentNumber(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected number")
}

fun main() = runBlocking {
    val root = File("../conformance")
    OpenTideConstants.open(file = File(root, "fixtures/predict/OTC_20991231.7.jsonl").path).use { client ->
        val release = client.release
        var points = 0
        var events = 0
        for (file in listOf("predict-currents", "predict-current-events")) {
            val cases = JsonParser.parse(File(root, "cases/$file.json").readText())["cases"].arrayValue().take(3)
            for (case in cases) {
                val step = case["steps"].arrayValue().first()
                val args = step["args"]
                val station = release.requireStation(args["station_id"].requiredText())
                check(station.recommendedSet != null) { "missing current set" }
                val start = Instant.parse(args["start"].requiredText())
                val stop = Instant.parse(args["stop"].requiredText())
                val bin = (args["bin_number"] as? JsonValue.Integer)?.value
                val expected = step["expect"]["prediction"]["items"].arrayValue()
                if (file == "predict-currents") {
                    val result = release.currents(station.stationId, start, stop, 600, bin)
                    check(result.items.size == expected.size)
                    result.items.zip(expected).forEach { (actual, item) ->
                        check(actual.time == Instant.parse(item["time"].requiredText()))
                        check(abs(actual.velocityMajorMs - currentNumber(item["velocity_major_ms"])) < 1e-9)
                        check(abs(actual.velocityMinorMs - currentNumber(item["velocity_minor_ms"])) < 1e-9)
                        check(abs(actual.speedMs - currentNumber(item["speed_ms"])) < 1e-9)
                        check(abs(actual.directionDeg!! - currentNumber(item["direction_deg"])) < 1e-8)
                        points++
                    }
                    val knots = release.currents(station, start, stop, 600, bin, units = "knots")
                    check(abs(knots.items.first().speed - result.items.first().speedMs / (1852.0 / 3600.0)) < 1e-12)
                } else {
                    val result = release.currentEvents(station.stationId, start, stop, bin)
                    check(result.items.size == expected.size) { "event count differs for ${case["id"].requiredText()}" }
                    result.items.zip(expected).forEach { (actual, item) ->
                        check(actual.time == Instant.parse(item["time"].requiredText()))
                        check(actual.type.value == item["type"].requiredText())
                        check(abs(actual.velocityMs - currentNumber(item["velocity_ms"])) < 1e-5)
                        check(actual.directionDeg == item["direction_deg"].optionalNumber())
                        events++
                    }
                }
            }
        }
        println("PASS $points public fixture current points, $events events and knots conversion")
    }
}
