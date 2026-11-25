package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM,
        autoUpdate = false, updateInterval = 1.0).use { client ->
        check(client.release.datestamp == "20991231")
        Thread.sleep(2500)
        check(client.station("OTC-T-0021")?.name == "Closing Pier")
        check(client.release.datestamp == "20991231")
    }
    val path = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    OpenTideConstants.open(file = path.path, mode = Mode.STREAM, autoUpdate = true, updateInterval = 1.0).use {
        Thread.sleep(1100)
        check(it.station("OTC-T-0001")?.name == "San Francisco")
    }
    println("PASS disabled auto update leaves release unchanged and file client stays pinned")
}
