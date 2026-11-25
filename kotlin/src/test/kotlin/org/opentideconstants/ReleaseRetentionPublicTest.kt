package org.opentideconstants

import java.lang.ref.WeakReference
import kotlinx.coroutines.runBlocking

private suspend fun updateWithoutRetainingOld(client: OpenTideConstants): WeakReference<Release> {
    val old = client.release
    check(old.datestamp == "20991231")
    val weak = WeakReference(old)
    check(client.update().updated)
    check(old.station("OTC-T-0021")?.name == "Closing Pier")
    return weak
}

fun main(args: Array<String>) = runBlocking {
    OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM).use { client ->
        val old = updateWithoutRetainingOld(client)
        kotlinx.coroutines.yield()
        repeat(30) {
            if (old.get() == null) return@repeat
            System.gc()
            Thread.sleep(100)
        }
        check(old.get() == null) { "unheld superseded release survived garbage collection" }
        check(client.release.datestamp == "20991231.2")
        println("PASS unheld old release collected while current release remains usable")
    }
}
