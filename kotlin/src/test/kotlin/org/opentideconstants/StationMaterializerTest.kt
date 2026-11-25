package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.json")
    val document = JsonParser.parse(fixture.readText()).objectValue()
    OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER).use { client ->
        val release = client.release
        val row = document["stations"].arrayValue().first { it["station_id"].optionalText() == "OTC-T-0001" }.objectValue()
        val station = StationMaterializer.materialize(row, release.conventions, release.licences, Kind.TIDE, "OTC-T-0001/noaa")
        check(station.name == "San Francisco" && station.isReference && station.isTide)
        check(station.aliases["noaa"] == listOf("9900001"))
        check(station.constantSets().map { it.setId } == listOf("OTC-T-0001/noaa", "OTC-T-0001/gesla-fit"))
        check(station.recommendedSet === station.constantSet("OTC-T-0001/noaa"))
        check(station.recommendedSet!!.constituent("M2")!!.amplitudeM == 0.5)
        check(station.recommendedSet!!.convention.conventionId == "noaa-greenwich-v1")
        check(station.recommendedSet!!.provenance.build!!.buildCommit == "89abcdef")
        check(station.constantSet("OTC-T-0001/gesla-fit")!!.validation.map { it.window } == listOf("2099-01", "2099-02"))
        check(station.raw === row)
        println("PASS station materialization on San Francisco fixture, sets, provenance, validation and aliases")
        if (args.contains("public")) {
            val actual = checkNotNull(release.station("OTC-T-0001"))
            check(actual.name == "San Francisco")
            println("PASS public station OTC-T-0001: ${actual.name}")
        }
    }
}
