package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    require(args.size == 3) { "Expected source row, set id and reference response paths" }
    val row = JsonParser.parse(File(args[0]).readText())
    val model = row["constant_sets"].arrayValue().single { it["set_id"].optionalText() == args[1] }
    val expected = File(args[2]).readLines().map { JsonParser.parse(it) }
        .first { it["result"]["datums"] !== JsonValue.Null }["result"]["datums"]["levels"].arrayValue()
    val actual = DatumFoundation.datumInfo(args[1], DatumFoundation.ticonMsl(row["station_id"].requiredText(), row, model, model["datum"]))
    listOf("mhhw", "mllw").forEach { key ->
        val want = expected.single { it["key"].optionalText() == key }
        val got = actual.levels.singleOrNull { it.key == key } ?: error("Missing reference datum level $key")
        check(got.valueM == want["value_m"].optionalNumber())
        check(got.kind == want["kind"].optionalText())
        check(got.method == want["method"].optionalText())
        check(got.sourceName == want["source_name"].optionalText())
        check(got.aboveChartM == want["above_chart_m"].optionalNumber())
        check(got.uncertaintyM == want["uncertainty_m"].optionalNumber())
        check(CacheJson.encode(got.dataSpan ?: JsonValue.Null).contentEquals(CacheJson.encode(want["data_span"])))
        check(got.flags == want["flags"].optionalArray().map { it.requiredText() })
    }
    println("PASS reference-bound TICON high/low datum metadata")
}
