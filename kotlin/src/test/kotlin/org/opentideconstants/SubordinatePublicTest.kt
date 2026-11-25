package org.opentideconstants

import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.jsonl").use { client ->
        val start = Instant.parse("2010-03-01T00:00:00Z")
        val stop = Instant.parse("2010-03-03T00:00:00Z")
        var failures = 0
        for ((name, run) in listOf<Pair<String, () -> Any>>(
            "tide-ratio" to { client.extremes("OTC-P-0030", start, stop) },
            "current" to { client.currentEvents("OTC-P-0050", start, stop) },
            "folded-ratio" to { client.heights("OTC-P-0035", start, stop) }
        )) {
            try { run(); println("PASS $name public fixture") } catch (error: Exception) {
                failures++
                println("FAIL $name: ${error.javaClass.simpleName}: ${error.message}")
            }
        }
        check(failures == 0) { "$failures public subordinate calls failed" }
        check(runCatching { client.heights("OTC-P-0030", start, stop) }.exceptionOrNull() is ExtremesOnlyException)
        check(runCatching { client.currents("OTC-P-0050", start, stop) }.exceptionOrNull() is ExtremesOnlyException)
        check(runCatching { client.extremes("OTC-P-0030", start, stop, offsetId = "missing") }.exceptionOrNull() is InvalidArgumentException)
        check(runCatching { client.extremes("OTC-P-0050", start, stop) }.exceptionOrNull() is QuantityMismatchException)
        check(runCatching { client.currentEvents("OTC-P-0030", start, stop) }.exceptionOrNull() is QuantityMismatchException)
        println("PASS subordinate curve, offset and quantity controls")

    }
}
