package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val url = args[0]
    val cache = args[1]
    OpenTideConstants.open(release = "20991231.2", baseUrl = url, cacheDir = cache, mode = Mode.STREAM).close()
    OpenTideConstants.open(baseUrl = url, cacheDir = cache, mode = Mode.STREAM).use { client ->
        check(client.loadedFrom == LoadedFrom.CACHE_AFTER_ERROR && client.lastError is NetworkException)
        check(client.checkForUpdate() == null)
        check(client.lastError == null && client.loadedFrom == LoadedFrom.CACHE_AFTER_ERROR)
        val result = client.update()
        check(!result.updated && result.from == "20991231.2" && result.to == "20991231.2")
        check(client.lastError == null && client.loadedFrom == LoadedFrom.CACHE_AFTER_ERROR)
    }
    println("PASS successful check and no-change update clear last error and retain loaded-from state")
}
