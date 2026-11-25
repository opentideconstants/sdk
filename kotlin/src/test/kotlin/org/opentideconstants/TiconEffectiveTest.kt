package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    require(args.size in 3..4) { "Expected mode and private input paths" }
    if (args[0] == "public") {
        val input = JsonParser.parse(File(args[2]).readText())
        OpenTideConstants.open(file = args[1], mode = Mode.STREAM).use { client ->
            val result = client.release.heightsAt(input["station_id"].requiredText(),
                listOf(Instant.parse("2025-01-01T00:00:00Z")), datum = "mhhw", setId = input["set_id"].requiredText())
            check(result.items.size == 1)
            if (args.size == 4) {
                val rows = File(args[3]).readLines().mapNotNull { runCatching { JsonParser.parse(it) }.getOrNull() }
                val expectedDatum = rows.first { it["result"]["datums"] !== JsonValue.Null }["result"]["datums"]
                val info = checkNotNull((client.release.datums(input["station_id"].requiredText(), setId = input["set_id"].requiredText()) as DatumsResult.One).info)
                check(info.setId == expectedDatum["set_id"].optionalText())
                check(info.zero == expectedDatum["zero"].optionalText())
                check(info.zeroName == expectedDatum["zero_name"].optionalText())
                check(info.chartDatum == expectedDatum["chart_datum"].optionalText())
                check(info.mslOffsetM == expectedDatum["msl_offset_m"].optionalNumber())
                val expectedLevels = expectedDatum["levels"].arrayValue()
                check(info.levels.size == expectedLevels.size)
                info.levels.zip(expectedLevels).forEach { (level, row) ->
                    check(level.key == row["key"].optionalText() && level.valueM == row["value_m"].optionalNumber())
                    check(level.aboveChartM == row["above_chart_m"].optionalNumber())
                    check(level.kind == row["kind"].optionalText() && level.method == row["method"].optionalText())
                    check(level.sourceName == row["source_name"].optionalText())
                    check(CacheJson.encode(level.epoch ?: JsonValue.Null).contentEquals(CacheJson.encode(row["epoch"])))
                    check(CacheJson.encode(level.dataSpan ?: JsonValue.Null).contentEquals(CacheJson.encode(row["data_span"])))
                    check(level.controlStationId == row["control_station_id"].optionalText())
                    check(level.controlSetId == row["control_set_id"].optionalText())
                    check(level.controlSourceId == row["control_source_id"].optionalText())
                    check(level.uncertaintyM == row["uncertainty_m"].optionalNumber())
                    check(level.uncertaintyBasis == row["uncertainty_basis"].optionalText())
                    check(level.flags == row["flags"].optionalArray().map { it.requiredText() })
                    check(CacheJson.encode(level.fallback ?: JsonValue.Null).contentEquals(CacheJson.encode(row["fallback"])))
                }
                val expectedPredictions = rows.map { it["result"]["prediction"] }.filter { it !== JsonValue.Null }
                check(expectedPredictions.size == 3)
                listOf("mhhw", "mllw", "mean_level").zip(expectedPredictions).forEach { (datum, expected) ->
                    val actual = if (datum == "mhhw") result else client.release.heightsAt(input["station_id"].requiredText(),
                        listOf(Instant.parse("2025-01-01T00:00:00Z")), datum = datum, setId = input["set_id"].requiredText())
                    val strings = mapOf("station_id" to actual.stationId, "timezone" to actual.timezone,
                        "method" to actual.method?.value, "set_id" to actual.setId, "convention_id" to actual.conventionId,
                        "astro_table_id" to actual.astroTableId, "reference_station_id" to actual.referenceStationId,
                        "datum" to actual.datum, "datum_name" to actual.datumName, "datum_kind" to actual.datumKind,
                        "tz" to actual.tz, "tz_version" to actual.tzVersion, "release" to actual.release,
                        "algorithm" to actual.algorithm, "requested_profile" to actual.requestedProfile,
                        "resolved_profile" to actual.resolvedProfile, "selection_status" to actual.selectionStatus,
                        "selection_evidence" to actual.selectionEvidence, "source" to actual.source)
                    strings.forEach { (key, value) -> check(value == expected[key].optionalText()) { "prediction field $key differs" } }
                    check(actual.datumUncertaintyM == expected["datum_uncertainty_m"].optionalNumber())
                    check(actual.referenceBin == expected["reference_bin"].optionalNumber()?.toLong())
                    check(expected["bin_number"] === JsonValue.Null && expected["omitted_event_types"] === JsonValue.Null)
                    val items = expected["items"].arrayValue()
                    check(actual.items.size == items.size)
                    actual.items.zip(items).forEach { (point, item) ->
                        check(point.time == Instant.parse(item["time"].requiredText()))
                        check(kotlin.math.abs(point.heightM - checkNotNull(item["height_m"].optionalNumber())) < 0.000001)
                        check(point.localTime == item["local_time"].optionalText())
                        check(point.utcOffsetS == item["utc_offset_s"].optionalNumber()?.toLong())
                    }
                }
                println("PASS authenticated TICON datum and prediction outputs match Python")
            }
            println("PASS real TICON observed-datum prediction")
        }
    } else {
        val station = JsonParser.parse(File(args[1]).readText())
        val response = File(args[2]).readLines().map { JsonParser.parse(it) }
            .first { it["result"]["datums"] !== JsonValue.Null }["result"]["datums"]
        val setId = response["set_id"].requiredText()
        val model = station["constant_sets"].arrayValue().single { it["set_id"].optionalText() == setId }
        val original = CacheJson.encode(station)
        listOf("mhhw", "mllw").forEach { key ->
            val effective = checkNotNull(DatumFoundation.ticonEffectiveDatum(station["station_id"].requiredText(), station, model, key))
            val level = DatumFoundation.datumInfo(setId, effective).levels.single { it.key == key }
            val expected = response["levels"].arrayValue().single { it["key"].optionalText() == key }
            check(level.valueM == expected["value_m"].optionalNumber())
            check(level.kind == expected["kind"].optionalText() && level.method == expected["method"].optionalText())
            check(level.sourceName == expected["source_name"].optionalText())
            check(level.flags == expected["flags"].optionalArray().map { it.requiredText() })
            check(CacheJson.encode(level.dataSpan ?: JsonValue.Null).contentEquals(CacheJson.encode(expected["data_span"])))
            check(level.uncertaintyM == expected["uncertainty_m"].optionalNumber())
            // Python's _datum uses the negative of a retained mean-relative level.
            check(-level.valueM == -checkNotNull(expected["value_m"].optionalNumber()))
        }
        check(DatumFoundation.ticonEffectiveDatum(station["station_id"].requiredText(), station, model, "chart") == null)
        check(CacheJson.encode(station).contentEquals(original))
        println("PASS TICON binding metadata and mean-relative offsets match Python reference")
    }
}
