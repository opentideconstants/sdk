package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlinx.coroutines.runBlocking

// Station lookups follow tombstone merged_into links (tests/fixtures/redirect).
fun main() = runBlocking {
    val root = File("../tests/fixtures/redirect")
    val at = listOf(Instant.parse("2099-06-01T00:00:00Z"))
    for ((file, mode) in listOf("OTC_20991231.2.json" to Mode.EAGER, "OTC_20991231.2.jsonl" to Mode.STREAM)) {
        OpenTideConstants.open(file = File(root, file).path, mode = mode).use { c ->
            fun redirected(asked: String, survivor: String) {
                for (station in listOf(checkNotNull(c.station(asked)), c.requireStation(asked))) {
                    check(station.stationId == survivor && station.redirectedFrom == asked) { "$mode $asked: ${station.stationId} ${station.redirectedFrom}" }
                }
            }
            // a direct lookup is not redirected
            check(c.station("OTC-T-0001")?.redirectedFrom == null && c.requireStation("OTC-T-0001").redirectedFrom == null)
            // one hop, several hops, and 8 links (the most a lookup follows)
            redirected("OTC-T-0005", "OTC-T-0001")
            check(c.tombstone("OTC-T-0005")?.mergedInto == "OTC-T-0001")
            redirected("OTC-T-0901", "OTC-T-0001")
            redirected("OTC-T-0931", "OTC-T-0001")
            // a loop, and 9 links, are invalid_release
            for (lookup in listOf<(String) -> Any?>({ c.station(it) }, { c.requireStation(it) })) {
                val loop = runCatching { lookup("OTC-T-0911") }.exceptionOrNull()
                check(loop is InvalidReleaseException && "OTC-T-0911 -> OTC-T-0912 -> OTC-T-0911" in loop.message.orEmpty()) { "$mode loop: $loop" }
                val long = runCatching { lookup("OTC-T-0930") }.exceptionOrNull()
                check(long is InvalidReleaseException && "more than 8 merged_into links" in long.message.orEmpty()) { "$mode 9 links: $long" }
            }
            // a tombstone without merged_into, a link to it, and a link to an id the release does not have: removals
            for (id in listOf("OTC-T-0921", "OTC-T-0922", "OTC-T-0923")) {
                check(c.station(id) == null) { "$mode $id" }
                val error = runCatching { c.requireStation(id) }.exceptionOrNull()
                check(error is StationRemovedException && error.fields["tombstone"].let { it is JsonValue && it.string("station_id") == id }) { "$mode $id: $error" }
            }
            check(c.tombstone("OTC-T-0921")?.mergedInto == "")
            check(runCatching { c.requireStation("OTC-T-9999") }.exceptionOrNull() is StationNotFoundException)
            // predictions by a removed id use the survivor; a redirected station is a station of its release
            val via = c.heightsAt("OTC-T-0901", at)
            val direct = c.heightsAt("OTC-T-0001", at)
            check(via.stationId == "OTC-T-0001")
            check(via.items.map { it.heightM } == direct.items.map { it.heightM })
            check(runCatching { c.heightsAt("OTC-T-0921", at) }.exceptionOrNull() is StationRemovedException)
            val station = checkNotNull(c.station("OTC-T-0005"))
            check(c.attribution(listOf(station)) == c.attribution(listOf(checkNotNull(c.station("OTC-T-0001")))))
            check(c.heightsAt(station, at).items.map { it.heightM } == direct.items.map { it.heightM })
        }
    }
    println("PASS redirect: one hop, several hops, a loop, 9 links, removals, predictions")
}
