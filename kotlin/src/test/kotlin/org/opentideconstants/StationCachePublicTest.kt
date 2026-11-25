package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val url = args[0]
    val cache = args[1]
    OpenTideConstants.open(release = "20991231.2", baseUrl = url, cacheDir = cache, mode = Mode.STREAM).use {
        check(it.requireStation("OTC-T-0001").name == "San Francisco")
    }
    OpenTideConstants.open(release = "20991231.2", cacheDir = cache, offline = true, mode = Mode.STREAM).use {
        check(it.requireStation("OTC-T-0001").name == "San Francisco")
        val missing = runCatching { it.requireStation("OTC-T-0002") }.exceptionOrNull()
        check(missing is OfflineException)
    }
    println("PASS remote cached station and offline miss")
}
