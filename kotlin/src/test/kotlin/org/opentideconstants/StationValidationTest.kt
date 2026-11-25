package org.opentideconstants

import java.io.File

fun main() {
    val dir = File("../conformance/fixtures/good")
    val metadata = JsonParser.parse(File(dir, "OTC_20991231.2.meta.json").readText()).objectValue()
    val rows = File(dir, "OTC_20991231.2.jsonl").readLines().filter { it.isNotBlank() }
        .map { JsonParser.parse(it).objectValue() }
    rows.forEach { StationValidation.validate(it, metadata) }
    println("PASS existing release: ${rows.size} station rows validate")
    for (name in listOf("aliases-not-object", "constituent-name-twice", "unresolved-convention", "unresolved-licence", "unresolved-recommended", "station-name-number", "lat-string", "datum-msl-string", "record-span-feb-31", "qc-flag-value-string")) {
        val document = JsonParser.parse(File("../conformance/fixtures/bad/$name/OTC_20991231.json").readText()).objectValue()
        val rejected = document["stations"].arrayValue().any { row ->
            runCatching { StationValidation.validate(row.objectValue(), document) }.exceptionOrNull() is InvalidReleaseException
        }
        check(rejected) { "Expected invalid station in $name" }
        println("PASS existing invalid station fixture: $name")
    }
}
