package org.opentideconstants

import java.io.File

fun main() {
    val root = File("../conformance/fixtures/predict-bad")
    val cases = listOf("astro-negative-speed", "astro-negative-speed-unused", "astro-short-v0u")
    for (name in cases) {
        val document = JsonParser.parse(File(root, "$name/OTC_20991231.7.json").readText())
        val table = document["astro_tables"].arrayValue().first().objectValue()
        val station = document["stations"].arrayValue().first { it["station_id"].optionalText() == "OTC-P-0005" }
        val constituents = station["constant_sets"].arrayValue().first()["constituents"].arrayValue()
        val error = runCatching { HarmonicSum(table, constituents) }.exceptionOrNull()
        check(error is InvalidArgumentException) { "$name did not reject the malformed table" }
        check(error.message?.contains("otc-test-predict-a") == true)
    }
    println("PASS three existing malformed astronomy tables rejected by harmonic prediction")
}
