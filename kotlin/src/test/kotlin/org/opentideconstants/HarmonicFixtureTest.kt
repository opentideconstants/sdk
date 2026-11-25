package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlin.math.floor

private fun number(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected number")
}

fun main() {
    val root = File("../conformance")
    val metadata = JsonParser.parse(File(root, "fixtures/predict/OTC_20991231.7.meta.json").readText())
    val table = metadata["astro_tables"].arrayValue().first().objectValue()
    val station = File(root, "fixtures/predict/OTC_20991231.7.jsonl").useLines { lines ->
        lines.map { JsonParser.parse(it) }.first { it["station_id"].optionalText() == "OTC-P-0001" }
    }
    val constituents = station["constant_sets"].arrayValue().first()["constituents"].arrayValue()
    val total = HarmonicSum(table, constituents)
    fun expected(file: String) = JsonParser.parse(File(root, "cases/$file.json").readText())["cases"]
        .arrayValue().first()["steps"].arrayValue().first()["expect"]["prediction"]["items"].arrayValue()
    val heights = expected("predict-heights")
    heights.forEach { item ->
        val time = Instant.parse(item["time"].requiredText()).epochSecond.toDouble()
        check(abs(total.value(time) - number(item["height_m"])) < 1e-9)
    }
    val start = Instant.parse("2010-03-01T00:00:00Z").epochSecond.toDouble()
    val stop = Instant.parse("2010-03-04T00:00:00Z").epochSecond.toDouble()
    val actual = harmonicEvents(total, start, stop)
    val extremes = expected("predict-extremes")
    check(actual.size == extremes.size)
    actual.zip(extremes).forEach { (event, item) ->
        check(floor(event.time + 0.5).toLong() == Instant.parse(item["time"].requiredText()).epochSecond)
        check(event.kind == item["type"].requiredText())
        check(abs(event.value - number(item["height_m"])) < 1e-5)
    }
    println("PASS ${heights.size} pinned heights and ${extremes.size} pinned extremes")
}
