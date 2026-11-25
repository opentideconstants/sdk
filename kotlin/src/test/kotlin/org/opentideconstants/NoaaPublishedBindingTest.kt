package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    require(args.size == 3) { "Expected mode, original release and private input paths" }
    if (args[0] == "subordinate") {
        val input = JsonParser.parse(File(args[2]).readText())
        OpenTideConstants.open(file = args[1], mode = Mode.STREAM).use { client ->
            val result = client.release.extremes(input["station_id"].requiredText(),
                Instant.parse("2025-01-01T00:00:00Z"), Instant.parse("2025-01-03T00:00:00Z"), datum = input["datum"].requiredText())
            val expected = input["prediction"]["items"].arrayValue()
            check(result.items.size == expected.size && expected.isNotEmpty())
            result.items.zip(expected).forEach { (actual, want) ->
                check(actual.time == Instant.parse(want["time"].requiredText()))
                check(kotlin.math.abs(actual.heightM - want["height_m"].optionalNumber()!!) < 1e-7)
            }
            println("PASS public subordinate chart extremes match Python")
        }
        return@runBlocking
    }
    if (args[0] == "guard") {
        val cases = JsonParser.parse(File(args[2]).readText()).arrayValue()
        OpenTideConstants.open(file = args[1], mode = Mode.STREAM).use { client ->
            for (item in cases) {
                val datum = item["datum"].requiredText()
                val result = client.release.heightsAt(item["station_id"].requiredText(),
                    listOf(Instant.parse("2025-01-01T00:00:00Z")), datum = datum, setId = item["set_id"].requiredText())
                check(result.items.size == 1)
                check(kotlin.math.abs(result.items.single().heightM - item["expected_height_m"].optionalNumber()!!) < 1e-7)
                println("PASS public prediction for $datum matches Python")
            }
        }
        return@runBlocking
    }
    if (args[0] == "helper") {
        val station = JsonParser.parse(File(args[1]).readText())
        val before = CacheJson.encode(station)
        val expected = JsonParser.parse(File(args[2]).readText())["result"]["datums"]
        val level = expected["levels"].arrayValue().single { it["method"].optionalText() == "published_msl_binding" }
        val key = level["key"].requiredText()
        val model = station["constant_sets"].arrayValue().single { it["set_id"].optionalText() == expected["set_id"].optionalText() }
        val result = checkNotNull(DatumFoundation.noaaPublishedDatum(station, model, key))
        val basis = result["basis"][key]
        check(result["named"][key].optionalNumber() == level["value_m"].optionalNumber())
        for (field in listOf("kind", "method", "source_name", "uncertainty_m", "flags")) {
            check(CacheJson.encode(basis[field]).contentEquals(CacheJson.encode(level[field])))
        }
        check(basis["epoch"].optionalText() == level["epoch"]["name"].optionalText())
        check(before.contentEquals(CacheJson.encode(station)))
        println("PASS original NOAA datum value and provenance match Python")
        return@runBlocking
    }
    val input = JsonParser.parse(File(args[2]).readText())
    OpenTideConstants.open(file = args[1], mode = Mode.STREAM).use { client ->
        val result = client.release.heightsAt(input["station_id"].requiredText(),
            listOf(Instant.parse("2025-01-01T00:00:00Z")), datum = input["datum_keys"].arrayValue().first().requiredText(),
            setId = input["set_id"].requiredText())
        check(result.items.size == 1)
        val expected = input["expected_height_m"].optionalNumber()
        if (expected != null) check(kotlin.math.abs(result.items.single().heightM - expected) < 1e-7)
        println("PASS original NOAA published-datum prediction")
    }
}
