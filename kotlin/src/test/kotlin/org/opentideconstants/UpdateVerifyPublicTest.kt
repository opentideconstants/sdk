package org.opentideconstants

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val automatic = args[3] == "auto"
    val verify = args[2].toBooleanStrict()
    OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.EAGER,
        verifyOnOpen = verify, autoUpdate = automatic, updateInterval = 0.05).use { client ->
        val held = client.release
        check(held.datestamp == "20991231")
        if (automatic) {
            delay(100)
            client.station("OTC-T-0021")
        } else {
            check(client.update().updated)
        }
        check(client.release.datestamp == "20991231.2")
        check(held.datestamp == "20991231" && held.station("OTC-T-0021") != null)
        println("PASS $automatic verify=$verify: updated with held release usable")
    }
}
