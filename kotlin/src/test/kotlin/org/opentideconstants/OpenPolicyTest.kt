package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val fixture = "../conformance/fixtures/knc/OTC_20991231.2.jsonl"
    val failures = mutableListOf<String>()
    for (mode in listOf(Mode.EAGER, Mode.STREAM)) {
        suspend fun trial(label: String, body: suspend () -> Unit) {
            try {
                body()
                println("PASS $mode $label")
            } catch (error: Exception) {
                failures.add("$mode $label: ${error.javaClass.simpleName}: ${error.message}")
                println("FAIL ${failures.last()}")
            }
        }
        trial("historical exclude") {
            OpenTideConstants.open(file = fixture, mode = mode, historicalOffsetsPolicy = "exclude").use {
                check(it.release.historicalOffsetsPolicy == "exclude")
            }
        }
        trial("commercial filter") {
            OpenTideConstants.open(file = fixture, mode = mode).use {
                check(it.search("KNC 0182").any { station -> station.stationId == "OTC-T-0182" })
            }
            OpenTideConstants.open(file = fixture, mode = mode, commercialOnly = true).use {
                check(it.search("KNC 0182").none { station -> station.stationId == "OTC-T-0182" })
                check(it.search("KNC 0181").any { station -> station.stationId == "OTC-T-0181" })
            }
        }
        trial("commercial upstream basis") {
            OpenTideConstants.open(file = fixture, mode = mode, commercialOnly = true, commercialBasis = "as_published_upstream").use {
                check(it.search("KNC 0182").none { station -> station.stationId == "OTC-T-0182" })
            }
        }
        trial("commercial recommendation") {
            OpenTideConstants.open(file = fixture, mode = mode, commercialOnly = true).use {
                check(it.requireStation("OTC-T-0181").recommendedSet?.setId == "OTC-T-0181/w-ok")
                check(it.requireStation("OTC-T-0182").recommendedSet?.setId == "OTC-T-0182/b-flag")
                check(it.requireStation("OTC-T-0183").recommendedSet == null)
            }
        }
    }
    check(failures.isEmpty()) { failures.joinToString("; ") }
}
