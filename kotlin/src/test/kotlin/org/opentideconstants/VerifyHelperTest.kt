package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val root = File("../conformance/fixtures")
    val good = File(root, "good")
    val stamp = "20991231.2"
    for (extension in listOf("json", "json.gz", "jsonl")) {
        val path = File(good, "OTC_$stamp.$extension")
        val opened = if (extension == "jsonl") listOf(path, File(good, "OTC_$stamp.meta.json")) else listOf(path)
        check(Verify.release(stamp, opened, null))
        println("PASS bounded verify $extension fixture")
    }
    val bad = File(root, "bad/wrong-sha256")
    val error = runCatching { Verify.release("20991231", listOf(File(bad, "OTC_20991231.jsonl"), File(bad, "OTC_20991231.meta.json")), null) }.exceptionOrNull()
    check(error is ChecksumException && error.code == "checksum_mismatch")
    println("PASS existing wrong-checksum fixture rejected")
    val missing = File(root, "bad/sha256-no-json-row")
    val noRow = runCatching { Verify.release("20991231", listOf(File(missing, "OTC_20991231.json.gz")), null) }.exceptionOrNull()
    check(noRow is ChecksumException && noRow.message?.contains("not listed") == true)
    println("PASS existing missing decompressed-JSON row rejected")
    val cached = Cache(File(args[0]))
    val cachedDir = cached.releaseDir("20991231.2")
    check(Verify.release("20991231.2", listOf(File(cachedDir, "OTC_20991231.2.jsonl"), File(cachedDir, "OTC_20991231.2.meta.json")), cached))
    val mismatch = Cache(File(args[1]))
    val mismatchDir = mismatch.releaseDir("20991231")
    val pointerError = runCatching { Verify.release("20991231", listOf(File(mismatchDir, "OTC_20991231.jsonl"), File(mismatchDir, "OTC_20991231.meta.json")), mismatch) }.exceptionOrNull()
    check(pointerError is ChecksumException && pointerError.message?.contains("pointer") == true)
    println("PASS existing matching and mismatched cached pointer bindings")
}
