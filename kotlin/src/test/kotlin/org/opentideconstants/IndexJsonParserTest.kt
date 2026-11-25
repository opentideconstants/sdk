package org.opentideconstants

import java.io.File

fun main() {
    val root = File("../conformance/fixtures")
    val good = File(root, "good/OTC_20991231.2.jsonl")
    for (line in good.readLines().filter { it.isNotBlank() }) {
        val bytes = line.toByteArray(Charsets.UTF_8)
        val full = Index.parse(bytes)
        val streamed = Index.parse(bytes, streamFull = true)
        check(indexValueMatches(full, streamed))
        val projected = Index.parse(bytes, forIndex = true)
        check(indexValueMatches(Index.project(full, 0, bytes.size, NameFold::fold), Index.project(projected, 0, bytes.size, NameFold::fold)))
    }
    for (directory in listOf("blank-line-nbsp", "blank-line-nul", "invalid-utf8")) {
        val bytes = File(root, "bad/$directory/OTC_20991231.jsonl").readBytes()
        var start = 0
        var invalid = 0
        for (end in 0..bytes.size) {
            if (end != bytes.size && bytes[end] != 10.toByte()) continue
            if (end > start) {
                val line = bytes.copyOfRange(start, end)
                val full = runCatching { Index.parse(line) }
                val streamed = runCatching { Index.parse(line, streamFull = true) }
                val projected = runCatching { Index.parse(line, forIndex = true) }
                check(full.isSuccess == streamed.isSuccess) { "$directory full parser mismatch" }
                check(full.isSuccess == projected.isSuccess) { "$directory parser mismatch" }
                if (full.isFailure) invalid++
            }
            start = end + 1
        }
        if (directory != "invalid-utf8") check(invalid > 0) { "$directory fixture did not exercise invalid JSON" }
    }
    println("PASS existing valid and invalid JSONL parser parity")
}
