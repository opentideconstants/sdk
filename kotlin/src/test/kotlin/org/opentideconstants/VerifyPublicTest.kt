package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val root = File("../conformance/fixtures/good")
    for (extension in listOf("json", "json.gz", "jsonl")) {
        val file = File(root, "OTC_20991231.2.$extension")
        val mode = if (extension == "jsonl") Mode.STREAM else Mode.EAGER
        OpenTideConstants.open(file = file.path, mode = mode).use { client ->
            check(client.verify())
            println("PASS public verify $extension")
        }
    }
}
