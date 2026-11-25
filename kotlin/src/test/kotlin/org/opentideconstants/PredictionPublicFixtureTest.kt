package org.opentideconstants

import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.jsonl").use { client ->
        val start = Instant.parse("2010-03-01T00:00:00Z")
        val stop = Instant.parse("2010-03-02T00:00:00Z")
        var failures = 0
        for ((name, run) in listOf<Pair<String, () -> Any>>(
            "heights" to { client.heights("OTC-P-0001", start, stop) },
            "extremes" to { client.extremes("OTC-P-0001", start, stop) }
        )) {
            try { run(); println("PASS $name public fixture") } catch (error: Exception) {
                failures++
                println("FAIL $name: ${error.javaClass.simpleName}: ${error.message}")
            }
        }
        check(failures == 0) { "$failures public prediction calls failed" }
        check(runCatching { client.heights("missing", start, stop, units = "bad") }.exceptionOrNull() is InvalidArgumentException)
        check(runCatching { client.heights("missing", stop, start) }.exceptionOrNull() is InvalidArgumentException)
        check(runCatching { client.heights("OTC-P-0001", start, stop, setId = "missing") }.exceptionOrNull() is InvalidArgumentException)
        check(runCatching { client.heights("OTC-P-0001", start, stop, offsetId = "missing") }.exceptionOrNull() is InvalidArgumentException)
        val held = client.heights("OTC-P-0001", start, stop)
        val local = held.toLocal()
        check(local.items.first().localTime == "2010-02-28T19:00:00-05:00")
        check(local.items.first().localDatetime()?.zone?.id == "America/New_York")
        val expected = held.items.first().heightM
        client.close()
        check(held.items.first().heightM == expected && local.items.first().time == start)
        check(runCatching { client.heights("OTC-P-0001", start, stop) }.exceptionOrNull() is FileException)
        println("PASS local-time, held result and error-order controls")

    }
}
