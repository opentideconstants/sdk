package org.opentideconstants

import java.io.File
import kotlin.math.abs
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    require(args.size == 3) { "Expected original release, private request and private Python reference" }
    val request = JsonParser.parse(File(args[1]).readText())
    val reference = JsonParser.parse(File(args[2]).readText())["output"].arrayValue()
    val expected = reference[2]["result"]["datums"]["levels"].arrayValue()
        .single { it["method"].optionalText() == "published_msl_binding" }
    val stationId = request["station_id"].requiredText()
    val setId = request["set_id"].requiredText()
    OpenTideConstants.open(file = args[0], mode = Mode.STREAM).use { client ->
        val result = client.release.datums(stationId, setId) as DatumsResult.One
        val level = checkNotNull(result.info).levels.single { it.key == expected["key"].requiredText() }
        check(level.method == expected["method"].optionalText())
        check(level.kind == expected["kind"].optionalText())
        check(level.sourceName == expected["source_name"].optionalText())
        check(abs(level.valueM - expected["value_m"].optionalNumber()!!) < 1e-9)
        check(level.flags == expected["flags"].arrayValue().map { it.requiredText() })
        check(CacheJson.encode(level.epoch ?: JsonValue.Null).contentEquals(CacheJson.encode(expected["epoch"])))
        val all = client.release.datums(stationId, allSets = true) as DatumsResult.All
        check(all.infos.single { it.setId == setId }.levels.any { it.key == level.key && it.method == level.method })
        val ranges = client.release.ranges(stationId, setId)
        val expectedRanges = reference[3]["result"]["ranges"]
        check(ranges.mn == expectedRanges["mn"].optionalNumber())
        check(ranges.gt == expectedRanges["gt"].optionalNumber())
        check(ranges.dhq == expectedRanges["dhq"].optionalNumber())
        check(ranges.dlq == expectedRanges["dlq"].optionalNumber())
        println("PASS authenticated NOAA datum and ranges match Python")
    }
}
