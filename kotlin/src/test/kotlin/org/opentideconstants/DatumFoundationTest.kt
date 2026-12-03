package org.opentideconstants

import kotlinx.coroutines.runBlocking
import java.io.File

fun main(args: Array<String>) = runBlocking {
    val file = when (args.single()) {
        "sources", "sources-helper" -> "../conformance/fixtures/good/OTC_20991231.2.jsonl"
        "profile" -> "../conformance/fixtures/profile/OTC_20991231.7.json"
        else -> "../conformance/fixtures/predict/OTC_20991231.7.json"
    }
    OpenTideConstants.open(file = file, mode = if (args.single().startsWith("sources")) Mode.STREAM else Mode.EAGER).use { client ->
        when (args.single()) {
            "sources" -> check(client.release.datumSources("OTC-T-0001").stationId == "OTC-T-0001")
            "sources-helper" -> {
                val cases = JsonParser.parse(File("../conformance/cases/datum-sources.json").readText())["cases"].arrayValue().take(6)
                cases.forEach { row ->
                    val step = row["steps"].arrayValue()[1]
                    val id = step["args"]["station_id"].requiredText()
                    val setId = step["args"]["set_id"].optionalText()
                    val actual = sourcesJson(client.release.datumSources(id, setId))
                    val expected = step["expect"]["datum_sources"]
                    check(CacheJson.encode(actual).contentEquals(CacheJson.encode(expected))) { "${row["id"].requiredText()} differs" }
                    println("PASS ${row["id"].requiredText()}")
                }
            }
            "profile" -> {
                val station = client.release.requireStation("OTC-P-0001")
                val selection = DatumFoundation.profileSelection("official", station, null, null)
                check(selection.setId == "OTC-P-0001/noaa")
                check(selection.effective == "official" && selection.selectionStatus == "unmeasured")
                check(runCatching { DatumFoundation.profileSelection("official", station, "different", null) }.exceptionOrNull() is InvalidArgumentException)
                println("PASS official profile selection on shared fixture")
            }
            "helpers" -> {
                val station = client.release.requireStation("OTC-P-0001")
                val constants = checkNotNull(station.recommendedSet)
                val actual = checkNotNull((client.release.datums(station) as DatumsResult.One).info)
                val expected = JsonParser.parse(File("../conformance/cases/predict-datums.json").readText())["cases"].arrayValue()
                    .first { it["id"].optionalText() == "predict-datums/list" }["steps"].arrayValue().first()["expect"]["datums"]
                check(actual.setId == expected["set_id"].optionalText())
                check(actual.zero == expected["zero"].optionalText())
                check(actual.zeroName == expected["zero_name"].optionalText())
                check(actual.chartDatum == expected["chart_datum"].optionalText())
                check(actual.mslOffsetM == expected["msl_offset_m"].optionalNumber())
                val expectedLevels = expected["levels"].arrayValue()
                check(actual.levels.size == expectedLevels.size)
                actual.levels.zip(expectedLevels).forEach { (level, row) ->
                    check(level.key == row["key"].optionalText())
                    check(level.valueM == row["value_m"].optionalNumber())
                    check(level.aboveChartM == row["above_chart_m"].optionalNumber())
                    check(level.kind == row["kind"].optionalText())
                    check(level.method == row["method"].optionalText())
                    check(level.sourceName == row["source_name"].optionalText())
                    check(CacheJson.encode(level.epoch ?: JsonValue.Null).contentEquals(CacheJson.encode(row["epoch"])))
                    check(CacheJson.encode(level.dataSpan ?: JsonValue.Null).contentEquals(CacheJson.encode(row["data_span"])))
                    check(level.controlStationId == row["control_station_id"].optionalText())
                    check(level.controlSetId == row["control_set_id"].optionalText())
                    check(level.controlSourceId == row["control_source_id"].optionalText())
                    check(level.uncertaintyM == row["uncertainty_m"].optionalNumber())
                    check(level.uncertaintyBasis == row["uncertainty_basis"].optionalText())
                    check(level.flags == row["flags"].arrayValue().map { it.requiredText() })
                }
                val default = DatumFoundation.profileSelection(null, station, null, null)
                check(default.effective == "observed-best" && default.selectionStatus == "unmeasured")
                check(DatumFoundation.profileSelection(null, station, constants.setId, null).setId == constants.setId)
                check(runCatching { DatumFoundation.profileSelection("wrong", station, null, null) }.exceptionOrNull() is InvalidArgumentException)
                check(runCatching { DatumFoundation.profileSelection(null, station, constants.setId, "offset") }.exceptionOrNull() is InvalidArgumentException)
                // OTC-P-0097 is a tombstone merged into OTC-P-0016: lookups by its id follow the redirect
                check(client.release.datumSources("OTC-P-0097").stationId == "OTC-P-0016")
                check(runCatching { client.release.datums("OTC-P-0097") }.isSuccess)
                check(runCatching { client.release.datumSources(station, "not-a-set") }.exceptionOrNull() is InvalidArgumentException)
                check(runCatching { client.release.datums("not-a-station") }.exceptionOrNull() is StationNotFoundException)
                check(runCatching { client.release.datums(station, "not-a-set") }.exceptionOrNull() is InvalidArgumentException)
                check((client.release.datums(station, allSets = true) as DatumsResult.All).infos.size == station.constantSets(true).size)
                OpenTideConstants.open(file = file, mode = Mode.EAGER).use { other ->
                    val foreign = other.release.requireStation("OTC-P-0001")
                    check(runCatching { client.release.datums(foreign) }.exceptionOrNull() is InvalidArgumentException)
                }
                println("PASS datum metadata matches shared predict-datums/list; profile routing matches reference")
            }
            else -> check(checkNotNull((client.release.datums("OTC-P-0001") as DatumsResult.One).info).levels.isNotEmpty())
        }
    }
}

private fun sourcesJson(value: DatumSources): JsonValue {
    fun text(value: String?) = value?.let { JsonValue.Text(it) } ?: JsonValue.Null
    fun list(values: List<String>) = JsonValue.Array(values.map { JsonValue.Text(it) })
    fun obj(vararg pairs: Pair<String, JsonValue>) = JsonValue.Object(mapOf(*pairs))
    return obj(
        "station_id" to text(value.stationId), "selected_set_id" to text(value.selectedSetId),
        "prediction_binding" to obj("chart_datum" to text(value.predictionBinding.chartDatum), "status" to text(value.predictionBinding.status), "limitations" to list(value.predictionBinding.limitations)),
        "declarations" to JsonValue.Array(value.declarations.map { item -> obj(
            "scope" to text(item.scope), "set_id" to text(item.setId), "source" to text(item.source), "source_record_id" to text(item.sourceRecordId),
            "source_version" to text(item.sourceVersion), "disposition" to text(item.disposition), "licence_id" to text(item.licenceId),
            "upstream_licence_id" to text(item.upstreamLicenceId), "published_set_ids" to list(item.publishedSetIds), "field_path" to text(item.fieldPath),
            "candidate" to (item.candidate ?: JsonValue.Null), "provenance" to (item.provenance ?: JsonValue.Null)) }),
        "alternative_paths" to JsonValue.Array(value.alternativePaths.map { item -> obj(
            "kind" to text(item.kind), "set_id" to text(item.setId), "offset_id" to text(item.offsetId), "reference_station_id" to text(item.referenceStationId),
            "chart_datum" to text(item.chartDatum), "datum" to (item.datum ?: JsonValue.Null), "qualifications" to JsonValue.Array(item.qualifications)) })
    )
}
