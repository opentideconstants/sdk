package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    println("public explicit release from local fixture server")
    OpenTideConstants.open(release = "20991231", baseUrl = args.single()).use {
        check(it.release.datestamp == "20991231")
        println("PASS public explicit release 20991231")
    }
}
