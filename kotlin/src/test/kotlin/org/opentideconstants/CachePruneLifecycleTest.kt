package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val client = OpenTideConstants.open(cacheDir = args.single(), offline = true, mode = Mode.STREAM)
    check(client.loadedFrom == LoadedFrom.CACHE && client.release.datestamp == "20991231.10")
    check(runCatching { client.prune(-1) }.exceptionOrNull() is InvalidArgumentException)
    check(client.prune(0) == listOf("20991231.2"))
    check(client.cachedReleases() == listOf("20991231.10"))
    client.close()
    check(runCatching { client.prune(0) }.exceptionOrNull() is FileException)
    println("PASS cached release protected; negative keep and closed client rejected")
}
