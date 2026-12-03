package org.opentideconstants

import java.io.File
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val rows = JsonParser.parse(File("../conformance/cases/predict-datums.json").readText())["cases"].arrayValue()
        .filter { it["id"].optionalText() in listOf("predict-datums/ranges", "predict-datums/ranges-mixed-kinds") }
    var failures = 0
    OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.jsonl", mode = Mode.STREAM).use { client ->
        for (row in rows) {
            val step = row["steps"].arrayValue().single()
            val stationId = step["args"]["station_id"].requiredText()
            val expected = step["expect"]["ranges"]
            for (mode in listOf("station-id", "station")) {
                try {
                    val actual = if (mode == "station-id") client.release.ranges(stationId) else client.release.ranges(client.release.requireStation(stationId))
                    val fields = mapOf("mn" to actual.mn, "gt" to actual.gt, "dhq" to actual.dhq, "dlq" to actual.dlq)
                    fields.forEach { (key, value) ->
                        val target = expected[key].optionalNumber()
                        check(if (target == null) value == null else value != null && abs(value - target) < 0.000001) { "$key differs" }
                    }
                    println("PASS public ${row["id"].requiredText()} $mode")
                } catch (error: Throwable) {
                    failures++
                    println("FAIL public ${row["id"].requiredText()} $mode: ${error::class.simpleName}: ${error.message}")
                }
            }
        }
        if (failures == 0) {
            check(runCatching { client.release.ranges("not-a-station") }.exceptionOrNull() is StationNotFoundException)
            // OTC-P-0097 is a tombstone merged into OTC-P-0016: ranges by its id follow the redirect
            check(runCatching { client.release.ranges("OTC-P-0097") }.isSuccess)
            check(runCatching { client.release.ranges("OTC-P-0001", setId = "not-a-set") }.exceptionOrNull() is InvalidArgumentException)
            println("PASS public missing, removed, and invalid-set controls")
        }
    }
    check(failures == 0) { "$failures public ranges calls failed" }
}
