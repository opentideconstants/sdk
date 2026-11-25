package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val client = OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM)
    client.use {
        val old = client.release
        check(old.datestamp == "20991231")
        check(client.checkForUpdate()?.datestamp == "20991231.2")
        val changed = client.update()
        check(changed.updated && changed.from == "20991231" && changed.to == "20991231.2")
        check(client.release.datestamp == "20991231.2")
        check(old.datestamp == "20991231" && old.station("OTC-T-0021")?.name == "Closing Pier")
        println("PASS update swaps to newer release and keeps held old release usable")
    }
}
