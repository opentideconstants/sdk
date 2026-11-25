package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args[0]
    val cache = args[1]
    val expected = JsonParser.parse(File("../conformance/fixtures/good/OTC_latest-f1.json").readText()).objectValue()
    fun checkFields(info: ReleaseInfo) {
        check(info.datestamp == "20991231.2")
        check(info.conceptDoi == expected["concept_doi"].optionalText())
        check(info.zenodoVersionDoi == expected["zenodo_version_doi"].optionalText())
        check(info.contentSha256 == expected["content_sha256"].requiredText())
        val expectedFiles = expected["files"].arrayValue()
        check(info.files.map { it.name } == expectedFiles.map { it["name"].requiredText() }.sorted())
        for (file in info.files) {
            val row = expectedFiles.first { it["name"].requiredText() == file.name }
            check(file.sha256 == row["sha256"].requiredText())
            check(file.size == (row["size"] as JsonValue.Integer).value)
            check(file.url == base + file.name)
        }
    }
    OpenTideConstants.open(baseUrl = base, cacheDir = cache).use { client ->
        when (args[2]) {
            "releases" -> repeat(2) {
                val releases = client.releases()
                check(releases.map { it.datestamp } == listOf("20991231.2", "20991231"))
                checkFields(releases.first())
            }
            "latest" -> repeat(2) { checkFields(client.latest()) }
            else -> error("unknown mode")
        }
        println("PASS public ${args[2]} from local fixture server")
    }
}
