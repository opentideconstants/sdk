package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val base = args[0]
    val cache = Cache(File(args[1]))
    val type = Class.forName("org.opentideconstants.CachedCatalog")
    val instance = type.getField("INSTANCE").get(null)
    val releases = type.getDeclaredMethod("releases", Cache::class.java, String::class.java)
    val store = type.getDeclaredMethod("store", Cache::class.java, String::class.java, ByteArray::class.java,
        String::class.java, String::class.java)
    val values = releases.invoke(instance, cache, base) as List<*>
    val expected = JsonParser.parse(File("../conformance/fixtures/good/OTC_latest-f1.json").readText()).objectValue()
    check(values.map { (it as ReleaseInfo).datestamp } == listOf("20991231.2", "20991231"))
    val first = values.first() as ReleaseInfo
    check(first.contentSha256 == expected["content_sha256"].requiredText())
    check(first.conceptDoi == expected["concept_doi"].optionalText())
    check(first.zenodoVersionDoi == expected["zenodo_version_doi"].optionalText())
    val expectedFiles = expected["files"].arrayValue()
    for (file in first.files) {
        val source = expectedFiles.first { it["name"].requiredText() == file.name }
        check(file.sha256 == source["sha256"].requiredText())
        check(file.size == (source["size"] as JsonValue.Integer).value)
        check(file.url == base + file.name)
    }
    val bytes = File("../conformance/fixtures/good/OTC_index.json").readBytes()
    store.invoke(instance, cache, "OTC_index.json", bytes, "\"kotlin-tag\"", base)
    val stored = checkNotNull(cache.readPointer("OTC_index.json"))
    check(stored.bytes.contentEquals(bytes) && stored.etag == "\"kotlin-tag\"")
    val latestBytes = File("../conformance/fixtures/good/OTC_latest-f1.json").readBytes()
    store.invoke(instance, cache, "OTC_latest-f1.json", latestBytes, "\"latest-tag\"", base)
    val latestPointer = checkNotNull(cache.readPointer("OTC_latest-f1.json"))
    check(latestPointer.bytes.contentEquals(latestBytes) && latestPointer.etag == "\"latest-tag\"")
    val emptyRoot = java.nio.file.Files.createTempDirectory("otc-empty-pointer").toFile()
    try {
        val error = runCatching { releases.invoke(instance, Cache(emptyRoot), base) }.exceptionOrNull()
        check((error as? java.lang.reflect.InvocationTargetException)?.cause is OfflineException)
    } finally {
        emptyRoot.deleteRecursively()
    }
    println("PASS shared cached catalog: complete source metadata and atomic pointer round trip")
}
