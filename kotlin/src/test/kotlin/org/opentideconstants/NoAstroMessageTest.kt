package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val cases = JsonParser.parse(File("../conformance/cases/predict-no-astro-table.json").readText())["cases"].arrayValue()
    val steps = cases.single()["steps"].arrayValue()
    var failures = 0
    OpenTideConstants.open(file = "../conformance/fixtures/predict-bad/no-astro-table/OTC_20991231.7.json", mode = Mode.EAGER).use { client ->
        steps.forEachIndexed { index, step ->
            val args = step["args"]
            val error = runCatching {
                client.release.heights(args["station_id"].requiredText(), Instant.parse(args["start"].requiredText()), Instant.parse(args["stop"].requiredText()))
            }.exceptionOrNull()
            val expected = step["expect"]["error_message"]["\$all"].arrayValue().map { it["\$contains"].requiredText() }
            val pass = error is NoAstroTableException && expected.all { error.message?.contains(it) == true }
            if (!pass) failures++
            println("${if (pass) "PASS" else "FAIL"} shared missing-table case $index: ${error?.javaClass?.simpleName}: ${error?.message}")
        }
    }
    OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.json", mode = Mode.EAGER).use { client ->
        val args = steps.first()["args"]
        val result = client.release.heights(args["station_id"].requiredText(), Instant.parse(args["start"].requiredText()), Instant.parse(args["stop"].requiredText()))
        check(result.items.isNotEmpty())
        println("PASS existing valid astronomy fixture")
    }
    check(failures == 0) { "$failures missing-table messages differ from the shared reference" }
}
