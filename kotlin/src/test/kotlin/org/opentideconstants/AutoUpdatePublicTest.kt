package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val client = OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM,
        autoUpdate = true, updateInterval = 1.0)
    client.use {
        val old = client.release
        check(old.datestamp == "20991231")
        Thread.sleep(2500)
        check(client.tombstone("OTC-T-0021") != null) // OTC-T-0021 is a tombstone in 20991231.2
        check(client.release.datestamp == "20991231.2")
        check(old.station("OTC-T-0021")?.name == "Closing Pier")
        println("PASS first due query updates and preserves held old release")
    }
}
