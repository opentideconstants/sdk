package org.opentideconstants

import java.io.File

fun main() {
    val root = File("../conformance/fixtures/good")
    val rows = File(root, "OTC_20991231.2.jsonl").readLines().map { JsonParser.parse(it).objectValue() }
    val entries = rows.map { IndexEntry(Index.project(it, 0, 1) { name -> name }, 0, 1) }
    val metadata = JsonParser.parse(File(root, "OTC_20991231.2.meta.json").readText())
    val licences = metadata["licences"].arrayValue().associate { item ->
        val id = item["licence_id"].requiredText()
        id to Licence(id, item["spdx"].requiredText(), item["provider"].requiredText(), null,
            item["attribution"].requiredText(), null, (item["commercial_use"] as JsonValue.Bool).value, null, null, item)
    }
    val documents = rows.associateBy { it["station_id"].requiredText() }
    val policy = DiscoveryEligibility(entries, licences, emptyMap(), "fallback", false, "strict") { documents[it] }
    val byId = entries.associateBy { it.id }
    fun eligible(id: String, source: String? = null, flagged: Boolean = false, fallback: Boolean = false) =
        policy.eligible(byId.getValue(id), source = source, includeFlagged = flagged, includeFallback = fallback)
    check(eligible("OTC-T-0001", "noaa"))
    check(!eligible("OTC-T-0001", "gesla-fit"))
    check(eligible("OTC-T-0001", "gesla-fit", flagged = true))
    check(!eligible("OTC-T-0002", "ticon-fallback"))
    check(eligible("OTC-T-0002", "ticon-fallback", flagged = true))
    check(eligible("OTC-T-0003", "noaa"))
    check(!eligible("OTC-T-0005"))
    println("PASS fixture eligibility: quality, fallback, reference and removed station")
}
