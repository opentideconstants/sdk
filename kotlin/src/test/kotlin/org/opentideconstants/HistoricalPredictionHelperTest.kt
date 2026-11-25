package org.opentideconstants

import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest

fun main(args: Array<String>) {
    require(args.size == 2) { "Expected private original binding and existing Python reference paths" }
    val binding = JsonParser.parse(File(args[0]).readText())
    val source = File(binding["path"].requiredText())
    fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    val rows = RandomAccessFile(source, "r").use { file ->
        binding["rows"].arrayValue().map { entry ->
            file.seek((entry["offset"] as JsonValue.Integer).value)
            val bytes = ByteArray((entry["length"] as JsonValue.Integer).value.toInt())
            file.readFully(bytes)
            check(sha(bytes) == entry["sha256"].requiredText())
            JsonParser.parse(bytes.toString(Charsets.UTF_8)).objectValue()
        }
    }
    val metadataBytes = File(source.path.removeSuffix(".jsonl") + ".meta.json").readBytes()
    check(sha(metadataBytes) == binding["metadata_sha256"].requiredText())
    val metadata = JsonParser.parse(metadataBytes.toString(Charsets.UTF_8))
    val licences = metadata["licences"].arrayValue().associate { raw ->
        val id = raw["licence_id"].requiredText()
        id to Licence(id, raw["spdx"].requiredText(), raw["provider"].requiredText(), raw["citation"].optionalText(),
            raw["attribution"].requiredText(), raw["url"].optionalText(), (raw["commercial_use"] as JsonValue.Bool).value,
            raw["restriction"].optionalText(), raw["terms_url"].optionalText(), raw)
    }
    val conventions = metadata["conventions"].arrayValue().associate { raw ->
        val id = raw["convention_id"].requiredText()
        id to Convention(id, PhaseReference.entries.firstOrNull { it.value == raw["phase_reference"].optionalText() } ?: PhaseReference.OTHER,
            raw["utc_offset_hours"].optionalNumber(), raw["v0_model"].requiredText(),
            NodalHandling.entries.firstOrNull { it.value == raw["nodal_handling"].optionalText() } ?: NodalHandling.OTHER,
            raw["nodal_formula_ids"].nullable(), raw["constituent_table_version"].requiredText(), raw["tables_sha256"].optionalText(),
            raw["canary"].nullable(), raw)
    }
    val pythonCells = JsonParser.parse(File(args[1]).readText())["cells"].arrayValue()
    val historical = rows.filter { it["subordinate_offsets"]["offset_id"] !== JsonValue.Null }
    check(historical.size == 2)
    historical.forEach { row ->
        val offsets = row["subordinate_offsets"]
        val reference = rows.single { it["station_id"].requiredText() == offsets["reference_station_id"].requiredText() }
        val selected = reference["constant_sets"].arrayValue().first {
            it["source"].optionalText() == "noaa" && it["quantity"].optionalText() == "water_level" &&
                it["qc_status"].optionalText() in listOf("ok", "flagged")
        }.objectValue()
        val selectedRoute = HistoricalPrediction.select(offsets, "fallback", licences, conventions, selected,
            betterPath = true, explicit = true, commercialOnly = false, tables = metadata["astro_tables"].arrayValue())
        check(selectedRoute.offsets === offsets && selectedRoute.reference === selected)
        val convention = conventions.getValue(selected["convention_id"].requiredText())
        check(selectedRoute.table["astro_table_id"].optionalText() == convention.raw["astro_table_id"].optionalText())
        val refused = runCatching { HistoricalPrediction.select(offsets, "fallback", licences, conventions, selected,
            betterPath = true, explicit = false, commercialOnly = false, tables = metadata["astro_tables"].arrayValue()) }.exceptionOrNull()
        check(refused is NoConstantsException)
        val stationId = row["station_id"].requiredText()
        val archived = pythonCells.filter { it["cell"].optionalText()?.contains("/$stationId/reference_2020_equivalence") == true }
        check(archived.isNotEmpty())
        val equivalence = offsets["vintage"]["reference_2020_equivalence"].requiredText()
        check(archived.all { it["pass"] is JsonValue.Bool && (it["pass"] as JsonValue.Bool).value && it["detail"].requiredText().trim('\'') == equivalence })
    }
    println("PASS both original historical reference bindings and table selection; archived Python equivalence labels agree")
}
