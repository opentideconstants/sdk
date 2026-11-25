package org.opentideconstants

import kotlinx.coroutines.runBlocking

private fun expectNull(info: DatumInfo?) = check(info == null) { "no-datum station must have a null datum" }
private fun expectPresent(info: DatumInfo?) = check(info != null)

fun main() = runBlocking {
    val file = "../conformance/fixtures/predict/OTC_20991231.7.jsonl"
    OpenTideConstants.open(file = file, mode = Mode.STREAM).use { client ->
        val value = client.release.datums("OTC-P-0050") as DatumsResult.One
        expectNull(value.info)
        val station = client.release.requireStation("OTC-P-0050")
        expectNull((client.release.datums(station) as DatumsResult.One).info)
        check((client.release.datums(station, allSets = true) as DatumsResult.All).infos.isEmpty())
        val ranges = client.release.ranges(station)
        check(ranges.mn == null && ranges.gt == null && ranges.dhq == null && ranges.dlq == null)
        expectPresent((client.release.datums("OTC-P-0001") as DatumsResult.One).info)
        check((client.release.datums("OTC-P-0001", allSets = true) as DatumsResult.All).infos.isNotEmpty())
        println("PASS public null datum, both overloads, empty ranges, existing one/all results")
    }
}
