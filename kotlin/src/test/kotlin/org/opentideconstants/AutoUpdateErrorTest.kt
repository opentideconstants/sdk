package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM,
        autoUpdate = true, updateInterval = 1.0).use { client ->
        check(client.release.datestamp == "20991231.2")
        Thread.sleep(1500)
        check(client.station("OTC-T-0001")?.name == "San Francisco")
        check(client.lastError is NetworkException && client.loadedFrom == LoadedFrom.DOWNLOAD)
        Thread.sleep(1500)
        check(client.station("OTC-T-0001")?.name == "San Francisco")
        check(client.lastError == null && client.loadedFrom == LoadedFrom.DOWNLOAD)
        println("PASS automatic update failure retains release and next successful check clears error")
    }
}
