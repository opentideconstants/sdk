package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.json")
    var failures = 0
    suspend fun verify(name: String, body: suspend () -> Unit) {
        try { body(); println("PASS $name") } catch (error: Exception) {
            failures++
            println("FAIL $name: ${error.javaClass.simpleName}: ${error.message}")
        }
    }
    OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER).use { client ->
        val release = client.release
        val reference = release.requireStation("OTC-T-0001")
        val subordinate = release.requireStation("OTC-T-0003")
        verify("stats") {
            val stats = release.stats
            check(stats.type == mapOf("reference" to 18L, "subordinate" to 2L))
            check(stats.kind == mapOf("current" to 1L, "tide" to 19L))
            check(stats.source["noaa"] == 4L && stats.qcStatus["no_constants"] == 1L)
        }
        verify("convention") { check(release.convention("noaa-greenwich-v1")?.conventionId == "noaa-greenwich-v1" && release.convention("missing") == null) }
        verify("licence") { check(release.licence("noaa")?.licenceId == "noaa" && release.licence("missing") == null) }
        verify("referenceStation") { check(release.referenceStation(subordinate)?.stationId == "OTC-T-0001" && release.referenceStation(reference) == null) }
        verify("subordinatesOf") { check(release.subordinatesOf(reference).map { it.stationId } == listOf("OTC-T-0003", "OTC-T-0004")) }
        verify("attribution all") {
            check(release.attribution() == "Tidal constants: OpenTideConstants 20991231.2, doi:10.5072/zenodo.1, CC BY 4.0. Sources: Example Tide Model Group: Example tide model, interpolated by OpenTideConstants tests.; Example Gauge Agency via GESLA: Contains synthetic test data in the style of GESLA-4.; Example Mapping Authority: Synthetic test data, Example Mapping Authority.; Example Ocean Service: Synthetic test data in the style of a public-domain US agency.")
        }
        verify("attribution subordinate") {
            check(release.attribution(listOf(subordinate)) == "Tidal constants: OpenTideConstants 20991231.2, doi:10.5072/zenodo.1, CC BY 4.0. Sources: Example Mapping Authority: Synthetic test data, Example Mapping Authority.; Example Ocean Service: Synthetic test data in the style of a public-domain US agency.")
        }
    }
    val restricted = File("../conformance/fixtures/v1/OTC_20991231.3.json")
    OpenTideConstants.open(file = restricted.path, mode = Mode.EAGER).use { client ->
        verify("attribution restricted") {
            val stations = listOf("OTC-T-0106", "OTC-T-0101").map { client.release.requireStation(it) }
            check(client.release.attribution(stations) == "Tidal constants: OpenTideConstants 20991231.3, doi:10.5072/zenodo.1, CC BY 4.0. Sources: Example Meteorological Agency: Synthetic test data in the style of JMA.; Example Ocean Service: Synthetic test data in the style of a public-domain US agency.. Non-commercial use only: Example Meteorological Agency (LicenseRef-JMA-Test, https://example.org/jma-test-terms)")
        }
    }
    OpenTideConstants.open(file = restricted.path, mode = Mode.EAGER, commercialOnly = true).use { client ->
        verify("attribution commercial") {
            val text = client.release.attribution()
            check(!text.contains("Non-commercial use only") && !text.contains("Example Meteorological Agency"))
        }
    }
    OpenTideConstants.open(file = "../conformance/fixtures/good/OTC_20991231.2.jsonl", mode = Mode.STREAM).use { client ->
        verify("stream metadata and relationships") {
            check(client.release.stats.type == mapOf("reference" to 18L, "subordinate" to 2L))
            val subordinate = client.release.requireStation("OTC-T-0003")
            check(client.release.referenceStation(subordinate)?.stationId == "OTC-T-0001")
            check(client.release.attribution(listOf(subordinate)).contains("Example Ocean Service"))
        }
    }
    val first = OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER)
    val second = OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER)
    val foreign = second.release.requireStation("OTC-T-0001")
    verify("foreign station") { check(runCatching { first.release.subordinatesOf(foreign) }.exceptionOrNull() is InvalidArgumentException) }
    val retained = first.release.requireStation("OTC-T-0001")
    first.close()
    verify("closed release") { check(runCatching { first.release.referenceStation(retained) }.exceptionOrNull() is FileException) }
    second.close()
    check(failures == 0) { "$failures fixture checks failed" }
}
