package org.opentideconstants

import java.io.File
import java.net.URL

fun main(args: Array<String>) {
    val base = args.single()
    val fixtures = File("../conformance/fixtures/good")
    val catalogSource = URL(base + "OTC_index.json")
    val catalogBytes = File(fixtures, "OTC_index.json").readBytes()
    val parsed = RemoteBootstrap.parseCatalog(catalogBytes, catalogSource)
    val online = RemoteBootstrap.catalog(base, 5.0, null)
    check(parsed.map { it.datestamp } == online.map { it.datestamp })
    check(parsed.zip(online).all { (cached, live) -> indexValueMatches(cached.raw, live.raw) && cached.files == live.files })
    val pointerSource = URL(base + "OTC_latest-f1.json")
    val pointerBytes = File(fixtures, "OTC_latest-f1.json").readBytes()
    val pointer = RemoteBootstrap.parsePointer(pointerBytes, pointerSource)
    val latest = RemoteBootstrap.latest(base, 5.0, null)
    check(pointer.datestamp == latest.datestamp && indexValueMatches(pointer.raw, latest.raw) && pointer.files == latest.files)
    println("PASS cached catalog and pointer match actual local HTTP entries and source values")
}
