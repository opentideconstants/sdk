package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    if (args.single() == "common") {
        for (mode in listOf(Mode.EAGER, Mode.STREAM)) {
            val client = OpenTideConstants.open(file = fixture.path, mode = mode)
            check(client.station("missing") == null)
            check(client.tombstone("OTC-T-0005")?.mergedInto == "OTC-T-0001")
            // a removed id follows its tombstone's merged_into to the surviving station
            check(client.requireStation("OTC-T-0005").let { it.stationId == "OTC-T-0001" && it.redirectedFrom == "OTC-T-0005" })
            check(runCatching { client.requireStation("missing") }.exceptionOrNull() is StationNotFoundException)
            check(client.iterStations().asSequence().any { it.stationId == "OTC-T-0001" })
            check(client.nearest(37.8063, -122.4659)?.station?.stationId == "OTC-T-0001")
            check(client.search("pier").map { it.stationId } == listOf("OTC-T-0022", "OTC-T-0004"))
            client.close()
            check(runCatching { client.station("OTC-T-0001") }.exceptionOrNull() is FileException)
        }
        println("PASS eager and stream common discovery and close")
        return@runBlocking
    }
    OpenTideConstants.open(file = fixture.path, mode = Mode.STREAM).use { client ->
        when (args.single()) {
            "station" -> {
                val station = checkNotNull(client.station("OTC-T-0001"))
                check(station.name == "San Francisco" && station.lat == 37.8063 && station.lon == -122.4659)
                println("PASS station OTC-T-0001 San Francisco 37.8063 -122.4659")
            }
            "search" -> {
                val ids = client.search("pier").map { it.stationId }
                check(ids == listOf("OTC-T-0022", "OTC-T-0004")) { "unexpected search IDs: $ids" }
                println("PASS search pier OTC-T-0022 OTC-T-0004")
            }
            "alias" -> {
                check(client.stationByAlias("noaa", "9900001")?.stationId == "OTC-T-0001")
                println("PASS NOAA alias selects OTC-T-0001")
            }
            "stations" -> {
                check(client.stations().any { it.stationId == "OTC-T-0001" })
                println("PASS station listing contains OTC-T-0001")
            }
            "bbox" -> {
                check(client.bbox(37.8, -122.5, 37.9, -122.4).any { it.stationId == "OTC-T-0001" })
                println("PASS bounding box includes OTC-T-0001")
            }
            "near" -> {
                check(client.near(37.8063, -122.4659, 1.0, 1).first().station.stationId == "OTC-T-0001")
                println("PASS nearby selects OTC-T-0001")
            }
            else -> error("unknown case")
        }
    }
}
