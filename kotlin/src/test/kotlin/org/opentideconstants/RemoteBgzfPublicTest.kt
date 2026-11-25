package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args[0]
    val cache = args[1]
    val fixture = JsonParser.parse(File("../tests/fixtures/good/OTC_20991231.2.json").readText()).objectValue()
    val ids = listOf("OTC-T-0001", "OTC-T-0002", "OTC-T-0003")
    fun assertRows(client: OpenTideConstants) {
        for (id in ids) {
            val expected = fixture["stations"].arrayValue().first { it["station_id"].requiredText() == id }
            check(indexValueMatches(client.requireStation(id).raw, expected))
        }
    }
    OpenTideConstants.open(release = "latest", baseUrl = base, cacheDir = cache).use { client ->
        check(client.loadedFrom == LoadedFrom.DOWNLOAD)
        assertRows(client)
    }
    OpenTideConstants.open(release = "latest", baseUrl = base, cacheDir = cache).use { client ->
        check(client.loadedFrom == LoadedFrom.CACHE)
        assertRows(client)
    }
    OpenTideConstants.open(cacheDir = cache, offline = true).use { client ->
        check(client.loadedFrom == LoadedFrom.CACHE)
        assertRows(client)
        check(runCatching { client.requireStation("OTC-T-0004") }.exceptionOrNull() is OfflineException)
    }
    println("PASS remote BGZF: three complete stations cached and available offline; uncached station unavailable")
}
