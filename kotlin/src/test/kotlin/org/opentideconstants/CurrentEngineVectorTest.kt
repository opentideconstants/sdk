package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlin.math.min
import kotlinx.coroutines.runBlocking

private fun vectorNumber(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected vector number")
}

private fun directionMatches(actual: Double?, expected: JsonValue, speed: Double): Boolean {
    val value = expected.optionalNumber()
    if (value == null || actual == null) return value == actual
    if (speed < 0.01) return true
    val delta = abs(actual - value)
    return min(delta, 360.0 - delta) <= 0.01
}

fun main() = runBlocking {
    val root = File("../conformance/vectors/1.0")
    val directory = kotlin.io.path.createTempDirectory("otc-current-vector-").toFile()
    try {
        val destination = File(directory, "OTC_20261011.json")
        File(root, "vectors-release.json").copyTo(destination)
        OpenTideConstants.open(file = destination.path, mode = Mode.EAGER).use { client ->
            val release = client.release
            val ids = setOf("OTC-V-SYNTHETIC-10", "OTC-V-SYNTHETIC-11", "OTC-V-SYNTHETIC-12")
            val vectors = JsonParser.parse(File(root, "vectors.json").readText())["vectors"].arrayValue()
            var count = 0
            var values = 0
            for (vector in vectors) {
                val args = vector["args"]
                val id = args["station_id"].optionalText()
                if (id !in ids) continue
                val station = release.requireStation(id!!)
                check(station.recommendedSet != null) { "missing current set" }
                val start = Instant.parse(args["start"].requiredText())
                val stop = Instant.parse(args["stop"].requiredText())
                val bin = (args["bin_number"] as? JsonValue.Integer)?.value
                val expected = vector["expect"]["prediction"]["items"].arrayValue()
                when (vector["op"].requiredText()) {
                    "currents" -> {
                        val step = (args["step_s"] as? JsonValue.Integer)?.value ?: 600L
                        val result = release.currents(station, start, stop, step, bin)
                        check(result.items.size == expected.size)
                        result.items.zip(expected).forEach { (actual, item) ->
                            check(actual.time == Instant.parse(item["time"].requiredText()))
                            check(abs(actual.velocityMajorMs - vectorNumber(item["velocity_major_ms"])) <= 1e-5)
                            check(abs(actual.velocityMinorMs - vectorNumber(item["velocity_minor_ms"])) <= 1e-5)
                            check(abs(actual.speedMs - vectorNumber(item["speed_ms"])) <= 1e-5)
                            check(directionMatches(actual.directionDeg, item["direction_deg"], actual.speedMs))
                            values++
                        }
                    }
                    "current_events" -> {
                        val result = release.currentEvents(station, start, stop, bin)
                        check(result.items.size == expected.size) { "event count differs for ${vector["id"].requiredText()}" }
                        result.items.zip(expected).forEach { (actual, item) ->
                            check(abs(actual.time.epochSecond - Instant.parse(item["time"].requiredText()).epochSecond) <= 1)
                            check(actual.type.value == item["type"].requiredText())
                            check(abs(actual.velocityMs - vectorNumber(item["velocity_ms"])) <= 1e-5)
                            check(directionMatches(actual.directionDeg, item["direction_deg"], abs(actual.velocityMs)))
                            values++
                        }
                    }
                    else -> continue
                }
                count++
            }
            check(count == 20)
            println("PASS $count public primary-current vectors, $values values")
        }
    } finally {
        directory.deleteRecursively()
    }
}
