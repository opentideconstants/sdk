package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val client = OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM)
    val old = client.release
    check(client.update().updated)
    check(old.station("OTC-T-0021")?.name == "Closing Pier")
    client.close()
    val error = runCatching { old.station("OTC-T-0021") }.exceptionOrNull()
    check(error is FileException) { "held old release remained usable after client close" }
    println("PASS held old release works after update and closes with client")
}
