package org.opentideconstants

import java.io.File

fun main() {
    val root = File("../conformance/fixtures")
    fun validate(directory: String, stamp: String) {
        val base = File(root, directory)
        val metadata = JsonParser.parse(File(base, "OTC_$stamp.meta.json").readText()).objectValue()
        val data = File(base, "OTC_$stamp.jsonl")
        Index.prepare(data, { it }, { }, { entries -> StationLinks.validate(metadata, entries, "fallback") }).close()
    }
    validate("good", "20991231.2")
    println("PASS existing good release graph")
    for (name in listOf("duplicate-alias", "duplicate-set-id", "duplicate-convention-id", "duplicate-licence-id", "unresolved-convention", "unresolved-licence", "unresolved-offsets-licence", "unresolved-recommended", "unresolved-reference-station")) {
        val error = runCatching { validate("bad/$name", "20991231") }.exceptionOrNull()
        check(error is InvalidReleaseException) { "$name: expected InvalidReleaseException, got $error" }
        println("PASS existing $name fixture rejected")
    }
}
