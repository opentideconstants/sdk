package org.opentideconstants

import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    require(args.size in 1..2) { "Expected private original source binding path and optional reference output" }
    val binding = JsonParser.parse(File(args[0]).readText())
    val source = File(binding["path"].requiredText())
    val (stationId, offsetId) = RandomAccessFile(source, "r").use { file ->
        binding["rows"].arrayValue().sortedBy { (it["length"] as JsonValue.Integer).value }.firstNotNullOf { entry ->
            file.seek((entry["offset"] as JsonValue.Integer).value)
            val bytes = ByteArray((entry["length"] as JsonValue.Integer).value.toInt())
            file.readFully(bytes)
            val hash = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
            check(hash == entry["sha256"].requiredText())
            val row = JsonParser.parse(bytes.toString(Charsets.UTF_8))
            row["subordinate_offsets"]["offset_id"].optionalText()?.let { row["station_id"].requiredText() to it }
        }
    }
    OpenTideConstants.open(file = source.path, mode = Mode.STREAM).use { client ->
        val result = client.release.extremes(stationId,
            Instant.parse("2025-01-01T00:00:00Z"), Instant.parse("2025-01-02T00:00:00Z"),
            offsetId = offsetId)
        check(result.items.isNotEmpty())
        if (args.size == 2) {
            val expected = File(args[1]).readLines().mapNotNull { runCatching { JsonParser.parse(it) }.getOrNull() }
                .first { it["result"]["prediction"] !== JsonValue.Null }["result"]["prediction"]
            val strings = mapOf("station_id" to result.stationId, "timezone" to result.timezone,
                "method" to result.method?.value, "set_id" to result.setId, "convention_id" to result.conventionId,
                "astro_table_id" to result.astroTableId, "reference_station_id" to result.referenceStationId,
                "datum" to result.datum, "datum_name" to result.datumName, "datum_kind" to result.datumKind,
                "tz" to result.tz, "tz_version" to result.tzVersion, "release" to result.release,
                "algorithm" to result.algorithm, "requested_profile" to result.requestedProfile,
                "resolved_profile" to result.resolvedProfile, "selection_status" to result.selectionStatus,
                "selection_evidence" to result.selectionEvidence, "source" to result.source)
            strings.forEach { (key, value) -> check(value == expected[key].optionalText()) { "prediction field $key differs" } }
            check(result.referenceBin == expected["reference_bin"].optionalNumber()?.toLong())
            check(result.datumUncertaintyM == expected["datum_uncertainty_m"].optionalNumber())
            val items = expected["items"].arrayValue()
            check(result.items.size == items.size)
            result.items.zip(items).forEach { (event, row) ->
                check(event.time == Instant.parse(row["time"].requiredText()))
                check(event.type.value == row["type"].requiredText())
                check(kotlin.math.abs(event.heightM - checkNotNull(row["height_m"].optionalNumber())) < 0.000001)
                check(event.localTime == row["local_time"].optionalText())
                check(event.utcOffsetS == row["utc_offset_s"].optionalNumber()?.toLong())
            }
            val offsets = client.release.requireStation(stationId).raw["subordinate_offsets"]
            val vintage = offsets["vintage"]
            check(result.historicalOffsets && result.offsetId == offsets["offset_id"].requiredText())
            check(result.offsetSource == offsets["source"].optionalText())
            check(result.offsetSourceVersion == offsets["source_version"].optionalText())
            check(result.currentValidity == vintage["current_validity"].optionalText())
            check(result.currentAccuracy == vintage["current_accuracy"].optionalText())
            check(result.reference2020Equivalence == vintage["reference_2020_equivalence"].optionalText())
            val reference = client.release.requireStation(checkNotNull(result.referenceStationId))
            val referenceSet = reference.constantSets(true).single { it.setId == result.referenceSetId }
            check(result.referenceSourceVersion == referenceSet.sourceVersion)
            check(result.sourceNote == "OTC historical-offset calculation using NOAA2020 parameters; retired NOAA profile; current validity unestablished; current accuracy unverified.")
            println("PASS historical public prediction matches Python and source provenance")
        }
        println("PASS original historical subordinate extremes")
    }
}
