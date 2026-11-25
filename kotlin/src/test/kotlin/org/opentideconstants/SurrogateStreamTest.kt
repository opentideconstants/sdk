package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val root = File("../conformance/fixtures")
    if (args.single() == "bad") {
        val path = File(root, "bad/lone-surrogate/OTC_20991231.jsonl")
        val error = runCatching { OpenTideConstants.open(file = path.path, mode = Mode.STREAM).close() }.exceptionOrNull()
        check(error is InvalidReleaseException) { "expected invalid_release, got ${error?.javaClass?.simpleName ?: "successful open"}" }
        println("PASS lone-surrogate STREAM rejects invalid release")
    } else if (args.single() == "unicode") {
        val valid = listOf("""{"name":"\ud83d\ude00"}""", """{"name":"😀"}""")
        for (text in valid) {
            val bytes = text.toByteArray(Charsets.UTF_8)
            check(Index.parse(bytes, forIndex = true)["name"].requiredText() == "😀")
            check(Index.parse(bytes, streamFull = true)["name"].requiredText() == "😀")
        }
        val invalid = """{"source_records":[{"retained_datums":["\udfff"]}]}""".toByteArray(Charsets.UTF_8)
        check(runCatching { Index.parse(invalid, forIndex = true) }.exceptionOrNull() is InvalidReleaseException)
        check(runCatching { Index.parse(invalid, streamFull = true) }.exceptionOrNull() is InvalidReleaseException)
        println("PASS valid supplementary characters and skipped-field surrogate validation")
    } else {
        val path = File(root, "good/OTC_20991231.2.jsonl")
        OpenTideConstants.open(file = path.path, mode = Mode.STREAM).use { check(it.release.stationCount == 20) }
        println("PASS valid STREAM control")
    }
}
