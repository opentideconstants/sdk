package org.opentideconstants

import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val file = "../conformance/fixtures/knc-predict/OTC_20991231.2.jsonl"
    val start = Instant.parse("2099-03-01T00:00:00Z")
    val stop = Instant.parse("2099-03-03T00:00:00Z")
    OpenTideConstants.open(file = file, mode = Mode.STREAM, commercialOnly = true).use { client ->
        val error = runCatching { client.release.heights("OTC-T-0183", start, stop) }.exceptionOrNull()
        check(error is NoConstantsException) { "unexpected error: $error" }
        if (!(error.message ?: "").contains("commercial_only")) {
            println("FAIL public commercial-only: ${error.code}: ${error.message}")
            throw AssertionError("commercial-only explanation missing")
        }
        println("PASS public commercial-only: ${error.code}: ${error.message}")
        val allowed = client.release.heights("OTC-T-0181", start, stop)
        check(allowed.setId == "OTC-T-0181/w-ok" && allowed.items.isNotEmpty())
        check(kotlin.math.abs(allowed.items.first().heightM - 0.26988704735101054) < 0.000001)
        println("PASS public commercial-only permitted prediction")
    }
    OpenTideConstants.open(file = file, mode = Mode.STREAM).use { client ->
        check(client.release.heights("OTC-T-0183", start, stop).items.isNotEmpty())
        println("PASS public ordinary-policy prediction")
    }
}
