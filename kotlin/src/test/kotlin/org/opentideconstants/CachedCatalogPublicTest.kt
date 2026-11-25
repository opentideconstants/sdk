package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args[0]
    val cache = args[1]
    OpenTideConstants.open(baseUrl = base, cacheDir = cache).close()
    OpenTideConstants.open(cacheDir = cache, offline = true).use { client ->
        when (args[2]) {
            "releases" -> check(client.releases().map { it.datestamp } == listOf("20991231.2", "20991231"))
            "latest" -> check(runCatching { client.latest() }.exceptionOrNull() is OfflineException)
            else -> error("unknown mode")
        }
        println("PASS public offline ${args[2]} from shared cached pointer")
    }
}
