package org.opentideconstants

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    val client = OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER)
    val licences = client.release.licences.associateBy { it.licenceId }
    val conventions = client.release.conventions.associateBy { it.conventionId }
    val scratch = Files.createTempDirectory("otc-discovery-").toFile()
    val cache = File(scratch, "index-v1.json")
    Index.prepare(fixture, NameFold::fold, {}, {}, cache).use { index ->
        check(index.rebuilt)
        var reads = 0
        val policy = DiscoveryEligibility(index.entries, licences, conventions, "fallback", false, "strict", index.rebuilt) { id ->
            reads++
            index.read(id)
        }
        val result = Discovery.search(index.entries, "Tromsø", 1, "exact") { policy.eligible(it) }.map { it.id }
        println("fixture=good search=Tromsø result=$result station_reads=$reads")
        check(result == listOf("OTC-T-0006"))
        check(reads == 0) { "fresh indexed discovery reread $reads station bodies" }
        val alameda = Discovery.search(index.entries, "Alameda", 1, "exact") { policy.eligible(it) }.map { it.id }
        val harbours = Discovery.search(index.entries, "Harbour", 3, null) { policy.eligible(it) }.map { it.id }
        check(alameda == listOf("OTC-T-0003"))
        check(harbours == listOf("OTC-T-0014", "OTC-T-0015", "OTC-T-0016"))
        check(reads == 0)
        println("fresh index Alameda=$alameda Harbour=$harbours station_reads=$reads")
    }
    Index.prepare(fixture, NameFold::fold, {}, {}, cache).use { index ->
        check(!index.rebuilt)
        var reads = 0
        val policy = DiscoveryEligibility(index.entries, licences, conventions, "fallback", false, "strict", index.rebuilt) { id ->
            reads++
            index.read(id)
        }
        val result = Discovery.search(index.entries, "Tromsø", 1, "exact") { policy.eligible(it) }.map { it.id }
        println("fixture=good reused_index search=Tromsø result=$result station_reads=$reads")
        check(result == listOf("OTC-T-0006"))
        check(reads > 0) { "reused index must conservatively hydrate missing policy fields" }
    }
    check(cache.delete())
    check(scratch.delete())
    OpenTideConstants.open(file = fixture.path, mode = Mode.STREAM).use { stream ->
        check(stream.search("Tromsø", 1, "exact").map { it.stationId } == listOf("OTC-T-0006"))
        println("PASS public stream search Tromsø OTC-T-0006")
    }
    client.close()
}
