package org.opentideconstants

import java.nio.file.Files

fun main(args: Array<String>) {
    val base = args.single()
    val catalog = RemoteBootstrap.catalog(base, 5.0, null)
    check(catalog.map { it.datestamp } == listOf("20991231.2", "20991231"))
    val selected = RemoteBootstrap.version(base, "20991231", 5.0, null)
    check(selected.datestamp == "20991231")
    val manifest = RemoteBootstrap.manifest(selected, 5.0, null)
    check(manifest.rows.containsKey("OTC_20991231.jsonl"))
    check(runCatching { RemoteBootstrap.version(base, "20900101", 5.0, null) }.exceptionOrNull() is ReleaseNotFoundException)
    println("PASS actual fixture catalog ordering, explicit version and checksum binding")
    val readerBase = base.replace("/good/", "/reader/")
    check(RemoteBootstrap.latest(readerBase, 5.0, null).datestamp == "20991231.3")
    println("PASS actual fixture latest pointer selects newest readable catalog entry")
    val directory = Files.createTempDirectory("otc-fallback-").toFile()
    try {
        val cache = Cache(directory)
        val stamp = "20991231"
        val marker = cache.releaseDir(stamp).resolve(".verified")
        marker.parentFile.mkdirs()
        marker.writeText("""{"datestamp":"20991231","format_version":"1.0","min_reader_version":"1.0","files":{}}""")
        val network = NetworkException("local fixture")
        check(RemoteBootstrap.fallbackCandidates(cache, "latest", OnNetworkError.USE_CACHE, network) == listOf(stamp))
        check(RemoteBootstrap.fallbackCandidates(cache, "latest", OnNetworkError.RAISE, network).isEmpty())
        check(RemoteBootstrap.fallbackCandidates(cache, stamp, OnNetworkError.USE_CACHE, network).isEmpty())
        check(RemoteBootstrap.fallbackCandidates(cache, "latest", OnNetworkError.USE_CACHE, InvalidReleaseException("bad source")).isEmpty())
        println("PASS cache fallback candidate only for latest network error with use_cache")
    } finally {
        directory.deleteRecursively()
    }
}
