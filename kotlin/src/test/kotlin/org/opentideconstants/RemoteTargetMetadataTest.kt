package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val fixture = JsonParser.parse(File("../conformance/fixtures/good/OTC_index.json").readText()).objectValue()
    val source = fixture["releases"].arrayValue().first().objectValue()
    val target = RemoteBootstrap.catalog(args.single(), 5.0, null).first()
    check(target.datestamp == source["datestamp"].requiredText())
    for (key in listOf("content_sha256", "concept_doi", "zenodo_version_doi")) {
        check(target.raw[key].optionalText() == source[key].optionalText()) { "catalog metadata mismatch: $key" }
    }
    println("PASS local catalog source metadata retained for ${target.datestamp}")
}
