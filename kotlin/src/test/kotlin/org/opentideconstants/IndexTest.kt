package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    if (args.firstOrNull() == "cross") { crossIndexTest(File(args[1])); return@runBlocking }
    if (args.firstOrNull() != "public") { indexTests(File(args.single())); return@runBlocking }
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    val client = OpenTideConstants.open(file = fixture.path, mode = Mode.STREAM)
    client.use {
        check(it.release.datestamp == "20991231.2")
        check(it.release.stationCount == 20)
        println("PASS public JSONL stream open: 20991231.2, 20 stations")
    }
}

private fun indexTests(scratch: File) {
    check(scratch.isDirectory)
    val root = File("../conformance/fixtures")
    val fold = fixtureFold()
    val file = File(root, "good/OTC_20991231.2.jsonl")
    val sourceRows = file.readLines().filter { it.isNotBlank() }.map { JsonParser.parse(it).objectValue() }
    var validated = 0
    val validate: (JsonValue.Object) -> Unit = { row ->
        check(sourceRows.any { indexValueMatches(it, row) })
        validated++
    }
    val validateEntries: (List<IndexEntry>) -> Unit = { rows ->
        check(rows.map { it.id } == sourceRows.map { it["station_id"].requiredText() })
        check(rows.count { it.status == "active" } == 20)
    }
    val indexPath = File(scratch, "index-v1.json")
    check(!indexPath.exists()) { "Use a fresh scratch directory" }
    Index.prepare(file, fold, validate, validateEntries, indexPath).use { index ->
        check(index.rebuilt && validated == 22)
        check(index.entries.size == 22)
        check(index.document["jsonl_size"].optionalNumber() == 25929.0)
        check(index.document["jsonl_sha256"].requiredText() == "84ba5c138d233be93c031bdec7b243caa72d27bbf6a7b3d0df14aa61fe36fab0")
        for (i in sourceRows.indices) {
            check(indexValueMatches(index.read(index.entries[i].id), sourceRows[i]))
        }
        val expected = listOf(
            Triple("San Francisco", 37.8063, -122.4659),
            Triple("South San Francisco", 37.665, -122.38),
            Triple("Alameda", 37.772, -122.3)
        )
        expected.forEachIndexed { i, (name, lat, lon) ->
            val row = index.read("OTC-T-000${i + 1}")
            check(row["name"].requiredText() == name && row["lat"].optionalNumber() == lat && row["lon"].optionalNumber() == lon)
        }
        println("PASS real JSONL rebuild: 22 spans; 20 active; original order; all source values; three named station values")
    }
    validated = 0
    val saved = indexPath.readBytes()
    val index = Index.prepare(file, fold, validate, validateEntries, indexPath)
    check(!index.rebuilt && validated == 0) { "Fresh index must not parse active stations" }
    check(indexPath.readBytes().contentEquals(saved))
    check(index.read("OTC-T-0001")["name"].requiredText() == "San Francisco")
    check(validated == 1)
    check(index.read("not-present") === JsonValue.Null)
    index.close()
    index.close()
    check(runCatching { index.read("OTC-T-0001") }.exceptionOrNull() is FileException)
    println("PASS authenticated reuse: no station validation at open; exactly one requested body validated; close enforced")

    // Reuse a real index with a different, unchanged release. It must be rebuilt.
    val previous = File(root, "good/OTC_20991231.jsonl")
    Index.prepare(previous, fold, { it["station_id"].requiredText() }, {}, indexPath).use {
        check(it.rebuilt && it.document["datestamp"].requiredText() == "20991231")
    }
    Index.prepare(file, fold, validate, validateEntries, indexPath).use { check(it.rebuilt) }
    println("PASS stale release identity invalidates and rebuilds index")

    val checksumPath = File(scratch, "checksum-index.json")
    Index.prepare(file, fold, validate, validateEntries, checksumPath).close()
    val badChecksum = File(root, "bad/jsonl-wrong-sha256/OTC_20991231.jsonl")
    val declared = File(badChecksum.parentFile, "OTC_20991231.sha256").readLines()
        .single { it.trim().endsWith(badChecksum.name) }.substringBefore(' ')
    var reachedValidation = false
    val error = runCatching {
        Index.prepare(badChecksum, fold, { reachedValidation = true }, { reachedValidation = true }, checksumPath, declared)
    }.exceptionOrNull()
    check(error is ChecksumException && !reachedValidation && !checksumPath.exists())
    println("PASS existing wrong-checksum fixture invalidates index before station validation")

    for (fixture in listOf("bad/blank-lines/OTC_20991231.jsonl", "bad/no-status/OTC_20991231.jsonl", "fold/OTC_20991231.2.jsonl", "order/OTC_20991231.2.jsonl", "chain/OTC_20991231.2.jsonl", "aliases/OTC_20991231.2.jsonl")) {
        val input = File(root, fixture)
        val rows = input.readLines().filter { it.isNotBlank() }.map { JsonParser.parse(it) }
        Index.prepare(input, fold, { it["station_id"].requiredText() }, {}).use { candidate ->
            check(candidate.entries.map { it.id } == rows.map { it["station_id"].requiredText() })
            candidate.entries.forEachIndexed { i, entry -> check(indexValueMatches(candidate.read(entry.id), rows[i])) }
            File(scratch, fixture.substringBefore('/') + "-" + input.name + ".index.json").writeBytes(CacheJson.encode(candidate.document))
        }
    }
    println("PASS ordinary blank-line, missing-status, Unicode fold, order, reference-chain and alias fixtures")

    val duplicate = File(root, "bad/duplicate-station-id/OTC_20991231.jsonl")
    check(runCatching { Index.prepare(duplicate, fold, {}, {}) }.exceptionOrNull() is InvalidReleaseException)
    println("PASS existing duplicate-station fixture rejected")

    // Expected bytes were independently checked with the Ruby cache encoder.
    val cacheCases = listOf(
        "null" to "null",
        "true" to "true",
        "false" to "false",
        "42" to "42",
        "9223372036854775807" to "9223372036854775807",
        "-0.0" to "0",
        "1.0" to "1",
        "1.0e-06" to "0.000001",
        "1.0e-07" to "1e-7",
        "1.0e+20" to "100000000000000000000",
        "1.0e+21" to "1e21",
        "1.0e+23" to "1e23",
        "37.8063" to "37.8063",
        "-122.4659" to "-122.4659",
        "1.2345678901234567" to "1.2345678901234567",
        "5.0e-324" to "5e-324",
        "1.7976931348623157e+308" to "1.7976931348623157e308",
        "{\"😀\":\"非ASCII\",\"\":\"x\",\"a\":\"\\\"\\\\\\n\\t\\u0000\"}" to "{\"a\":\"\\\"\\\\\\u000a\\u0009\\u0000\",\"\":\"x\",\"😀\":\"非ASCII\"}",
        "[\"é\",{},[]]" to "[\"é\",{},[]]"
    )
    cacheCases.forEach { (input, expected) ->
        check(CacheJson.encode(JsonParser.parse(input)).toString(Charsets.UTF_8) == expected)
    }
    println("PASS cache JSON bytes match independent Ruby serializer for ${cacheCases.size} ordinary values")
}

private fun fixtureFold(): (String) -> String {
    val foldMap = JsonParser.parse(File("../conformance/name_fold.json").readText())["map"].objectValue().values
        .mapKeys { it.key.toInt(16) }.mapValues { it.value.requiredText() }
    return { name ->
        buildString {
            name.codePoints().forEach { point -> append(foldMap[point] ?: String(Character.toChars(point))) }
        }.replace(Regex("[ \\t\\n\\r\\u000c\\u000b]+"), " ").trim(' ')
    }
}

private fun crossIndexTest(indexPath: File) {
    val file = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    val source = file.readLines().map { JsonParser.parse(it) }
    val original = indexPath.readBytes()
    var validations = 0
    Index.prepare(file, fixtureFold(), { validations++ }, {}, indexPath).use { index ->
        check(!index.rebuilt && validations == 0)
        check(index.document["by"].requiredText() == "opentideconstants-ruby/0.1.0")
        index.entries.forEachIndexed { i, entry -> check(indexValueMatches(index.read(entry.id), source[i])) }
        check(validations == 22)
    }
    check(indexPath.readBytes().contentEquals(original))
    println("PASS actual Ruby index reused unchanged; all 22 original station bodies match, including private set summaries")
}
