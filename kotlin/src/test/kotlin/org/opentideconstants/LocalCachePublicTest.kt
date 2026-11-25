package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val path = File("../conformance/fixtures/order/OTC_20991231.2.jsonl")
    OpenTideConstants.open(file = path.path, cacheDir = args.single(), mode = Mode.STREAM).use { client ->
        check(client.cachedReleases() == listOf("20991231.10", "20991231.2"))
        println("PASS public file client lists Ruby reference cache in counter order")
    }
}
