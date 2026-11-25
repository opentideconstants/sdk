package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val base = args[0]
    val type = Class.forName("org.opentideconstants.ReleaseCatalog")
    val instance = type.getField("INSTANCE").get(null)
    val releases = type.getDeclaredMethod("releases", String::class.java, Double::class.javaPrimitiveType, String::class.java)
    val latest = type.getDeclaredMethod("latest", String::class.java, Double::class.javaPrimitiveType, String::class.java)
    val values = releases.invoke(instance, base, 10.0, null) as List<*>
    val expected = JsonParser.parse(File("../conformance/fixtures/good/OTC_latest-f1.json").readText()).objectValue()
    check(values.map { (it as ReleaseInfo).datestamp } == listOf("20991231.2", "20991231"))
    val first = values.first() as ReleaseInfo
    check(first.contentSha256 == expected["content_sha256"].requiredText())
    check(first.conceptDoi == expected["concept_doi"].optionalText())
    check(first.zenodoVersionDoi == expected["zenodo_version_doi"].optionalText())
    val sourceFiles = expected["files"].arrayValue()
    check(first.files.map { it.name } == sourceFiles.map { it["name"].requiredText() }.sorted())
    for (file in first.files) {
        val source = sourceFiles.first { it["name"].requiredText() == file.name }
        check(file.sha256 == source["sha256"].requiredText())
        check(file.size == (source["size"] as JsonValue.Integer).value)
        check(file.url == base + file.name)
    }
    val newest = latest.invoke(instance, base, 10.0, null) as ReleaseInfo
    check(newest.datestamp == first.datestamp && newest.contentSha256 == first.contentSha256)
    println("PASS online release catalog: order, source fields, file metadata and latest")
}
