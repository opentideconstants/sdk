package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

private fun numeric(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected number")
}

fun main() = runBlocking {
    val root = File("../conformance")
    val client = OpenTideConstants.open(file = File(root, "fixtures/predict/OTC_20991231.7.jsonl").path)
    client.use {
        val release = client.release
        val station = release.requireStation("OTC-P-0001")
        val set = station.constantSet("OTC-P-0001/noaa") ?: error("fixture set missing")
        fun expected(file: String) = JsonParser.parse(File(root, "cases/$file.json").readText())["cases"]
            .arrayValue().first()["steps"].arrayValue().first()["expect"]["prediction"]["items"].arrayValue()
        val start = Instant.parse("2010-03-01T00:00:00Z")
        val end = Instant.parse("2010-03-02T00:00:00Z")
        val points = expected("predict-heights")
        val times = PredictionEngine.timeGrid(start, end, 600)
        val heights = release.heights(station.stationId, start, end, 600)
        check(heights.items.size == points.size)
        heights.items.zip(points).forEach { (actual, item) ->
            check(actual.time == Instant.parse(item["time"].requiredText()))
            check(abs(actual.heightM - numeric(item["height_m"])) < 1e-9)
        }
        check(heights.stationId == station.stationId && heights.setId == set.setId && heights.datumName == "mean_level")
        val feet = release.heightsAt(station, times.take(1), units = "feet")
        check(abs(feet.items.first().height - heights.items.first().heightM / 0.3048) < 1e-12)
        val datumCases = JsonParser.parse(File(root, "cases/predict-datum.json").readText())["cases"].arrayValue()
        for (case in datumCases.take(4)) {
            val step = case["steps"].arrayValue().first()
            val args = step["args"]
            val expectedDatum = step["expect"]["prediction"]
            val actual = release.heightsAt(station,
                args["times"].arrayValue().map { Instant.parse(it.requiredText()) }, datum = args["datum"].optionalText())
            val item = expectedDatum["items"].arrayValue().first()
            check(abs(actual.items.first().heightM - numeric(item["height_m"])) < 1e-9)
            check(actual.datumName == expectedDatum["datum_name"].optionalText())
        }
        val expectedExtremes = expected("predict-extremes")
        val extremes = release.extremes(station.stationId, start, Instant.parse("2010-03-04T00:00:00Z"))
        check(extremes.items.size == expectedExtremes.size)
        extremes.items.zip(expectedExtremes).forEach { (actual, item) ->
            check(actual.time == Instant.parse(item["time"].requiredText()))
            check(actual.type.value == item["type"].requiredText())
            check(abs(actual.heightM - numeric(item["height_m"])) < 1e-5)
        }
        println("PASS ${points.size} public fixture heights, ${expectedExtremes.size} extremes, four datums and feet conversion")
    }
}
