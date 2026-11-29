package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

private fun vectorNumber(value: JsonValue): Double = when (value) {
    is JsonValue.Number -> value.value
    is JsonValue.Integer -> value.value.toDouble()
    else -> error("expected vector number")
}

fun main() = runBlocking {
    val root = File("../conformance/vectors/1.0")
    val directory = kotlin.io.path.createTempDirectory("otc-vector-").toFile()
    val source = File(root, "vectors-release.json")
    val destination = File(directory, "OTC_20261011.json")
    source.copyTo(destination)
    try {
        val client = OpenTideConstants.open(file = destination.path, mode = Mode.EAGER)
        client.use {
            val release = client.release
            val ids = setOf("OTC-V-SYNTHETIC-01", "OTC-V-SYNTHETIC-03", "OTC-V-SYNTHETIC-06", "OTC-V-SYNTHETIC-08")
            val vectors = JsonParser.parse(File(root, "vectors.json").readText())["vectors"].arrayValue()
            var accepted = 0
            var checkedValues = 0
            for (vector in vectors) {
                val args = vector["args"]
                val id = args["station_id"].optionalText()
                if (id !in ids) continue
                val station = release.requireStation(id!!)
                check(station.recommendedSet != null) { "missing recommended vector set: $id" }
                val expected = vector["expect"]["prediction"]["items"].arrayValue()
                when (vector["op"].requiredText()) {
                    "heights_at" -> {
                        val times = args["times"].arrayValue().map { Instant.parse(it.requiredText()) }
                        val result = release.heightsAt(station, times, datum = args["datum"].optionalText())
                        check(result.items.size == expected.size)
                        result.items.zip(expected).forEach { (actual, item) ->
                            check(actual.time == Instant.parse(item["time"].requiredText()))
                            check(abs(actual.heightM - vectorNumber(item["height_m"])) <= 1e-5)
                            checkedValues++
                        }
                    }
                    "extremes" -> {
                        val result = release.extremes(station, Instant.parse(args["start"].requiredText()),
                            Instant.parse(args["stop"].requiredText()), datum = args["datum"].optionalText())
                        check(result.items.size == expected.size) { "event count differs for ${vector["id"].requiredText()}" }
                        result.items.zip(expected).forEach { (actual, item) ->
                            check(abs(actual.time.epochSecond - Instant.parse(item["time"].requiredText()).epochSecond) <= 1)
                            check(actual.type.value == item["type"].requiredText())
                            check(abs(actual.heightM - vectorNumber(item["height_m"])) <= 1e-5)
                            checkedValues++
                        }
                    }
                    else -> continue
                }
                accepted++
            }
            check(accepted == 16)
            println("PASS $accepted public primary-water-level vectors, $checkedValues values")
        }
    } finally {
        directory.deleteRecursively()
    }
}
