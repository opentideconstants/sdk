package org.opentideconstants

import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    when (args.firstOrNull()) {
        "public" -> publicFold()
        "public-native" -> OpenTideConstants.open(file = args[1], mode = Mode.EAGER).use { client ->
            check(client.release.station(args[2]) != null)
        }
        "native" -> nativeHistory(File(args[1]))
        "helpers" -> helperFixtures()
        else -> error("Expected helpers, public, native <binding>, or public-native <file> <station>")
    }
}

private suspend fun publicFold() {
    val fixture = File("../conformance/fixtures/fold/OTC_20991231.2.json")
    OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER).use { client ->
        println("PASS public open of unchanged fold fixture")
        val actual = client.release.search("Ħamrun").map { it.stationId }
        check(actual == listOf("OTC-T-0161")) { "Ħamrun: $actual" }
        println("PASS public folded search Ħamrun: $actual")
    }
}

private suspend fun helperFixtures() {
    val client = OpenTideConstants.open(file = "../conformance/fixtures/fold/OTC_20991231.2.json", mode = Mode.EAGER)
    val rows = client.release.documents
    check(NameFold.fold(rows.getValue("OTC-T-0161")["name"].requiredText()) == "hamrun")
    val rules = JsonParser.parse(File("../conformance/cases/rules.json").readText())["cases"].arrayValue()
        .single { it["id"].optionalText() == "rules/pk08/fold-rules" }
    for (step in rules["steps"].arrayValue()) {
        val expected = step["expect"]["station_ids"].arrayValue().map { it.requiredText() }
        val foldedQuery = NameFold.fold(step["args"]["name"].requiredText())
        // This exercises the fold seam on the same fixture and expected IDs, not Release.search.
        val actual = rows.values.filter { NameFold.fold(it["name"].requiredText()) == foldedQuery }
            .map { it["station_id"].requiredText() }
        check(actual == expected) { "Fold fixture mismatch: $actual vs $expected" }
    }
    client.close()
    check(NameFold.fold(rows.getValue("OTC-T-0165")["name"].requiredText()) == "ποροσ")
    val examples = linkedMapOf(
        "Tromsø" to "tromso", "Ålesund" to "alesund", "Łeba" to "leba", "Straße" to "strasse",
        "Æbeltoft" to "aebeltoft", "Œuf" to "oeuf", "Đakovo" to "dakovo", "Þórshöfn" to "thorshofn",
        "İzmir" to "izmir", "Ħal Għargħur" to "hal gharghur", "ŦANA ŧana" to "tana tana",
        "ŊAMA ŋama" to "nama nama", "ĸangerlussuaq" to "kangerlussuaq", "Diyarbakır" to "diyarbakir",
        "Viðey Ðalur" to "videy dalur", "ΠΌΡΟΣ Πόρος" to "ποροσ ποροσ", "Paral·lel" to "parallel",
        "Saint\u00a0Malo" to "saint malo", "North\u0085Cape" to "north cape",
        " \tSan\n\r\u000c\u000b Francisco  " to "san francisco", "東京🌊" to "東京🌊",
        "\u0000Harbour\u0000" to "\u0000harbour\u0000", "\u2003A\u2003" to "\u2003a\u2003",
        "A\u0301" to "a\u0301", "" to "", " \t\n" to ""
    )
    for ((input, expected) in examples) check(NameFold.fold(input) == expected)
    val table = JsonParser.parse(File("../conformance/name_fold.json").readText())["map"].objectValue().values
    for ((point, value) in table) {
        val expected = value.requiredText().replace(Regex("[ \\t\\n\\r\\u000c\\u000b]+"), " ").trim(' ')
        check(NameFold.fold(String(Character.toChars(point.toInt(16)))) == expected) { "Fold entry $point" }
    }
    println("PASS shared fold-rules fixture, literal Unicode cases, and ${table.size} table entries")

    val good = OpenTideConstants.open(file = "../conformance/fixtures/good/OTC_20991231.2.json", mode = Mode.EAGER)
    val offsets = good.release.documents.getValue("OTC-T-0003")["subordinate_offsets"]
    val model = HistoricalOffsets.materialize(offsets, stationId = "OTC-T-0003")
    check(model.referenceStationId == "OTC-T-0001")
    check(model.offsetId == "OTC-T-0003/subordinate-offsets/OTC-T-0001")
    check(model.vintage == null && model.provenance == null && model.qcFlags.isEmpty())
    check(model.source == null && model.sourceType == null && model.qcStatus == null && model.fallback == null)
    check(model.timeOffsetHighMin == offsets["time_offset_high_min"].optionalNumber())
    check(model.timeOffsetLowMin == offsets["time_offset_low_min"].optionalNumber())
    check(model.heightOffsetHigh == offsets["height_offset_high"].optionalNumber())
    check(model.heightOffsetLow == offsets["height_offset_low"].optionalNumber())
    check(!HistoricalOffsets.eligible(offsets, "fallback", emptyMap(), emptyMap(), null, false))
    good.close()
    check(model.referenceStationId == "OTC-T-0001" && model.qcFlags.isEmpty())
    println("PASS ordinary fixture offset fields, routing identity, and retained model after close")

    val bad = JsonParser.parse(File("../conformance/fixtures/bad/offsets-number-string/OTC_20991231.json").readText())
    val badOffsets = bad["stations"].arrayValue().first { it["subordinate_offsets"] !== JsonValue.Null }["subordinate_offsets"]
    check(runCatching { HistoricalOffsets.validate(badOffsets) }.exceptionOrNull() is InvalidReleaseException)
    println("PASS existing ordinary invalid-offset fixture rejected")
}

private fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes)
    .joinToString("") { "%02x".format(it) }

// A private binding locates original bytes; no native input or private locator is embedded here.
private fun nativeHistory(bindingFile: File) {
    val binding = JsonParser.parse(bindingFile.readText())
    val input = File(binding["path"].requiredText())
    check(input.length() == (binding["size"] as JsonValue.Integer).value)
    val rows = RandomAccessFile(input, "r").use { file ->
        binding["rows"].arrayValue().associate { entry ->
            file.seek((entry["offset"] as JsonValue.Integer).value)
            val bytes = ByteArray((entry["length"] as JsonValue.Integer).value.toInt())
            file.readFully(bytes)
            check(sha256(bytes) == entry["sha256"].requiredText())
            entry["station_id"].requiredText() to JsonParser.parse(bytes.toString(Charsets.UTF_8)).objectValue()
        }
    }
    val metaBytes = File(input.path.removeSuffix(".jsonl") + ".meta.json").readBytes()
    check(sha256(metaBytes) == binding["metadata_sha256"].requiredText())
    val meta = JsonParser.parse(metaBytes.toString(Charsets.UTF_8))
    val licences = meta["licences"].arrayValue().associate { raw ->
        val id = raw["licence_id"].requiredText()
        id to Licence(id, raw["spdx"].requiredText(), raw["provider"].requiredText(), raw["citation"].optionalText(),
            raw["attribution"].requiredText(), raw["url"].optionalText(), (raw["commercial_use"] as JsonValue.Bool).value,
            raw["restriction"].optionalText(), raw["terms_url"].optionalText(), raw)
    }
    val conventions = meta["conventions"].arrayValue().associate { raw ->
        val id = raw["convention_id"].requiredText()
        id to Convention(id, PhaseReference.entries.firstOrNull { it.value == raw["phase_reference"].optionalText() } ?: PhaseReference.OTHER,
            raw["utc_offset_hours"].optionalNumber(), raw["v0_model"].requiredText(),
            NodalHandling.entries.firstOrNull { it.value == raw["nodal_handling"].optionalText() } ?: NodalHandling.OTHER,
            raw["nodal_formula_ids"].nullable(), raw["constituent_table_version"].requiredText(), raw["tables_sha256"].optionalText(),
            raw["canary"].nullable(), raw)
    }
    val historical = rows.values.filter { it["subordinate_offsets"]["offset_id"] !== JsonValue.Null }
    check(historical.size == 2)
    for (station in historical) {
        val own = station["subordinate_offsets"]
        val reference = rows.getValue(own["reference_station_id"].requiredText())["constant_sets"].arrayValue()
            .first { it["source"].optionalText() == "noaa" && it["quantity"].optionalText() == "water_level" }.objectValue()
        HistoricalOffsets.validate(own)
        val model = HistoricalOffsets.materialize(own)
        val atlantic = model.offsetId == "noaa-2020-atlantic-table2-2513"
        check(model.source == "noaa" && model.sourceType == SourceType.OFFICIAL && model.qcStatus == QcStatus.FLAGGED)
        check(model.timeOffsetHighMin == if (atlantic) 4.0 else -35.0)
        check(model.timeOffsetLowMin == if (atlantic) 15.0 else -31.0)
        check(model.heightOffsetHigh == if (atlantic) 0.84 else -0.06096)
        check(model.heightOffsetLow == if (atlantic) 1.0 else 0.0)
        check(model.heightAdjustedType == if (atlantic) HeightAdjustedType.R else HeightAdjustedType.A)
        check(model.qcFlags.map { it.flag } == listOf(QcFlagName.FALLBACK_HISTORICAL_OFFSETS))
        check(model.fallback?.reason == FallbackReason.HISTORICAL_OFFSETS)
        val vintage = checkNotNull(model.vintage)
        val provenance = checkNotNull(model.provenance)
        check(vintage.publicationYear == 2020.0 && vintage.currentValidity == "unestablished" && vintage.currentAccuracy == "unverified")
        check(vintage.removalEvents === own["vintage"]["removal_events"])
        check(provenance.inputSha256 == own["provenance"]["input_sha256"].arrayValue().map { it.requiredText() })
        check(provenance.referenceBinding === own["provenance"]["reference_binding"])
        check(provenance.idCrosswalk === own["provenance"]["id_crosswalk"])
        check(provenance.rawRowText == own["provenance"]["raw_row_text"].requiredText())
        check(provenance.rawValuesJson == own["provenance"]["raw_values_json"].requiredText())
        check(HistoricalOffsets.eligible(own, "fallback", licences, conventions, reference, false))
        check(HistoricalOffsets.eligible(own, "fallback", licences, conventions, reference, true, explicit = true))
        check(!HistoricalOffsets.eligible(own, "fallback", licences, conventions, reference, true))
        check(!HistoricalOffsets.eligible(own, "exclude", licences, conventions, reference, false, explicit = true))
        check(!HistoricalOffsets.eligible(own, "fallback", licences, conventions, null, false))
        val unrelated = rows.values.filter { it !== station }.flatMap { it["constant_sets"].optionalArray() }
            .first { it["source"].optionalText() == "fes2022" }.objectValue()
        check(!HistoricalOffsets.eligible(own, "fallback", licences, conventions, unrelated, false))
        val commercial = licences.getValue(own["licence_id"].requiredText()).commercialUse &&
            licences.getValue(reference["licence_id"].requiredText()).commercialUse
        check(HistoricalOffsets.eligible(own, "fallback", licences, conventions, reference, false, commercialOnly = true) == commercial)
        val ownLicenceFailure = runCatching {
            HistoricalOffsets.eligible(own, "exclude", emptyMap(), conventions, null, true)
        }.exceptionOrNull()
        check(ownLicenceFailure is InvalidReleaseException && ownLicenceFailure.message == "historical own licence does not resolve")
        val selection = HistoricalOffsets.requireEligible(own, "fallback", licences, conventions, reference, false)
        check(selection.offsets === own && selection.reference === reference)
        val refusal = runCatching { HistoricalOffsets.requireEligible(own, "exclude", licences, conventions, reference, false, explicit = true) }.exceptionOrNull()
        check(refusal is NoConstantsException && refusal.fields == mapOf("policy" to "exclude", "selection" to "explicit"))
        println("PASS native historical ${model.offsetId}: exact fields, retention, auto/explicit/exclude, selected reference, rights")
    }
}
