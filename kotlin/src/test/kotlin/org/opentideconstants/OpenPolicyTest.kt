package org.opentideconstants

import java.io.File
import java.time.Instant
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
        trial("strict commercial prediction preserves the requested profile") {
            val cases = JsonParser.parse(File("../conformance/cases/predict-commercial-only.json").readText())
            val commercialCase = cases["cases"].arrayValue()
                .single { it["id"].requiredText() == "predict-commercial-only/followup-profile-strict" }
            val scratch = kotlin.io.path.createTempDirectory("otc-commercial-profile-").toFile()
            try {
                for (step in commercialCase["steps"].arrayValue()) {
                    if (step["driver"].optionalText() != "write") continue
                    File(scratch, step["path"].requiredText().substringAfterLast('/')).writeText(step["text"].requiredText())
                }
                val path = File(scratch, "OTC_20991231.7.jsonl").path
                val stationId = "OTC-P-0001"
                val setId = "$stationId/gesla-fit"
                val times = listOf(Instant.parse("2027-01-01T12:00:00Z"))
                val start = Instant.parse("2027-01-01T08:00:00Z")
                val stop = Instant.parse("2027-01-02T08:00:00Z")
                OpenTideConstants.open(file = path, mode = mode, commercialOnly = true, commercialBasis = "strict").use { client ->
                    val heights = client.release.heightsAt(stationId, times)
                    val extremes = client.release.extremes(stationId, start, stop)
                    check(heights.setId == setId && extremes.setId == setId)
                    check(heights.requestedProfile == "observed-best" && extremes.requestedProfile == "observed-best") {
                        "fallback lost requested profile: heights=${heights.requestedProfile}, extremes=${extremes.requestedProfile}"
                    }
                    check(heights.resolvedProfile == null && extremes.resolvedProfile == null)
                    check(heights.selectionStatus == "unmeasured" && extremes.selectionStatus == "unmeasured")
                    check(heights.selectionEvidence == null && extremes.selectionEvidence == null)
                    val explicit = client.release.heightsAt(stationId, times, setId = setId)
                    check(explicit.requestedProfile == null && explicit.resolvedProfile == null && explicit.selectionStatus == null)
                    check(heights.items.map { it.heightM } == explicit.items.map { it.heightM })
                }
            } finally {
                scratch.deleteRecursively()
            }
        }
    }
    check(failures.isEmpty()) { failures.joinToString("; ") }
}
