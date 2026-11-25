package org.opentideconstants

fun main(args: Array<String>) {
    val target = RemoteBootstrap.latest(args.single(), 10.0, null)
    check(target.datestamp == "20991231.2")
    val manifest = RemoteBootstrap.manifest(target, 10.0, null)
    check(manifest.rows.containsKey("OTC_20991231.2.jsonl"))
    check(manifest.rows.containsKey("OTC_20991231.2.meta.json"))
    println("PASS local HTTP pointer and authenticated manifest")
}
