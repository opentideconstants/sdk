package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val baseUrl = args.single()
    println("public open from local fixture server: $baseUrl")
    OpenTideConstants.open(release = "latest", baseUrl = baseUrl).use { client ->
        check(client.release.datestamp == "20991231.2")
        println("PASS public remote open 20991231.2")
    }
}
