package org.opentideconstants

import java.io.File

fun main() {
    val root = JsonParser.parse(File("../conformance/fixtures/good/OTC_20991231.2.json").readText())
    val entries = root["stations"].arrayValue().mapIndexed { index, row ->
        IndexEntry(Index.project(row.objectValue(), index.toLong(), 1, NameFold::fold), index.toLong(), 1)
    }
    val active: (IndexEntry) -> Boolean = { it.status == "active" }
    check(Discovery.alias(entries, "noaa", "9900001")?.id == "OTC-T-0001")
    check(Discovery.search(entries, "TROMSØ", null, null, active).map { it.id } == listOf("OTC-T-0006"))
    check(Discovery.search(entries, "Harbour", 3, null, active).map { it.id } == listOf("OTC-T-0014", "OTC-T-0015", "OTC-T-0016"))
    check(Discovery.search(entries, "Harbour", null, "exact", active).map { it.id } == listOf("OTC-T-0014", "OTC-T-0015"))
    val permitted: (IndexEntry) -> Boolean = { it.id == "OTC-T-0015" }
    check(Discovery.search(entries, "Harbour", null, null, permitted).map { it.id } == listOf("OTC-T-0015"))
    val bbox = Discovery.bbox(entries, 37.8, -122.5, 37.9, -122.4, null, active)
    check(bbox.any { it.id == "OTC-T-0001" })
    val near = Discovery.near(entries, 37.8063, -122.4659, 1.0, 1, active)
    check(near.single().second.id == "OTC-T-0001" && near.single().first == 0.0)
    println("PASS fixture lookup, alias, search ordering, filters, bbox and near")
}
