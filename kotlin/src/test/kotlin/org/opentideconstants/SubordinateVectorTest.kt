package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

private fun subordinateVectorNumber(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected number")
}

fun main() = runBlocking {
    val root = File("../conformance/vectors/1.0")
    val directory = kotlin.io.path.createTempDirectory("otc-subordinate-vector-").toFile()
    try {
        val path = File(directory, "OTC_20261011.json")
        File(root, "vectors-release.json").copyTo(path)
        OpenTideConstants.open(file = path.path, mode = Mode.EAGER).use { client ->
            val release = client.release
            val ids = setOf("OTC-V-SYNTHETIC-02", "OTC-V-SYNTHETIC-04", "OTC-V-SYNTHETIC-05",
                "OTC-V-SYNTHETIC-07", "OTC-V-SYNTHETIC-13", "OTC-V-SYNTHETIC-09")
            val vectors = JsonParser.parse(File(root, "vectors.json").readText())["vectors"].arrayValue()
            var checked = 0
            var values = 0
            for (vector in vectors) {
                val args = vector["args"]
                val id = args["station_id"].optionalText()
                if (id !in ids) continue
                val station = release.requireStation(id!!)
                val op = vector["op"].requiredText()

                val expected = vector["expect"]["prediction"]["items"].arrayValue()
                when (op) {
                    "heights_at" -> {
                        val times = args["times"].arrayValue().map { Instant.parse(it.requiredText()) }
                        val result = release.heightsAt(station, times, datum = args["datum"].optionalText())
                        check(result.items.size == expected.size)
                        result.items.zip(expected).forEach { (item, row) ->
                            check(item.time == Instant.parse(row["time"].requiredText()))
                            check(abs(item.heightM - subordinateVectorNumber(row["height_m"])) <= 1e-5)
                            values++
                        }
                    }
                    "extremes" -> {
                        val result = release.extremes(station, Instant.parse(args["start"].requiredText()),
                            Instant.parse(args["stop"].requiredText()), datum = args["datum"].optionalText())
                        check(result.items.size == expected.size) { "count ${vector["id"].requiredText()}" }
                        result.items.zip(expected).forEach { (item, row) ->
                            check(abs(item.time.epochSecond - Instant.parse(row["time"].requiredText()).epochSecond) <= 1)
                            check(item.type.value == row["type"].requiredText())
                            check(abs(item.heightM - subordinateVectorNumber(row["height_m"])) <= 1e-5)
                            values++
                        }
                    }
                    "current_events" -> {
                        val result = release.currentEvents(station, Instant.parse(args["start"].requiredText()),
                            Instant.parse(args["stop"].requiredText()), binNumber = (args["bin_number"] as? JsonValue.Integer)?.value)
                        check(result.items.size == expected.size) { "count ${vector["id"].requiredText()}" }
                        result.items.zip(expected).forEach { (item, row) ->
                            check(abs(item.time.epochSecond - Instant.parse(row["time"].requiredText()).epochSecond) <= 1)
                            check(item.type.value == row["type"].requiredText())
                            check(abs(item.velocityMs - subordinateVectorNumber(row["velocity_ms"])) <= 1e-5)
                            check(item.directionDeg == row["direction_deg"].optionalNumber())
                            values++
                        }
                    }
                    else -> continue
                }
                checked++
            }
            check(checked == 20)
            println("PASS $checked public subordinate vectors, $values prediction values")
        }
    } finally {
        directory.deleteRecursively()
    }
}
