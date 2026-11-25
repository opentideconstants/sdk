package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args[0]
    val cache = args[1]
    OpenTideConstants.open(baseUrl = base, cacheDir = cache).use { check(it.release.datestamp == "20991231.2") }
    OpenTideConstants.open(release = "20991231.2", cacheDir = cache, offline = true).use { client ->
        check(client.loadedFrom == LoadedFrom.CACHE && client.release.stationCount == 20)
    }
    OpenTideConstants.open(baseUrl = "http://127.0.0.1:9/", cacheDir = cache, timeout = 0.2).use { client ->
        check(client.loadedFrom == LoadedFrom.CACHE_AFTER_ERROR)
        check(client.lastError is NetworkException)
        check(client.release.datestamp == "20991231.2")
        check(client.release.stationCount == 20)
    }
    check(runCatching {
        OpenTideConstants.open(baseUrl = "http://127.0.0.1:9/", cacheDir = cache,
            timeout = 0.2, onNetworkError = OnNetworkError.RAISE).close()
    }.exceptionOrNull() is NetworkException)
    check(runCatching {
        OpenTideConstants.open(release = "20991231", baseUrl = "http://127.0.0.1:9/",
            cacheDir = cache, timeout = 0.2).close()
    }.exceptionOrNull() is NetworkException)
    println("PASS verified latest cache fallback after actual network failure; raise and pinned requests do not fall back")
}
