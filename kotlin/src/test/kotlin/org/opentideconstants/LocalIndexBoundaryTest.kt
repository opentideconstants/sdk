package org.opentideconstants

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val source = File("../conformance/fixtures/good")
    val directory = Files.createTempDirectory("otc-local-index-control-").toFile()
    try {
        for (name in listOf("OTC_20991231.2.jsonl", "OTC_20991231.2.meta.json", "OTC_20991231.2.sha256")) {
            File(source, name).copyTo(File(directory, name))
        }
        OpenTideConstants.open(file = File(directory, "OTC_20991231.2.jsonl").path, mode = Mode.STREAM).use { client ->
            check(client.release.requireStation("OTC-T-0001").name == "San Francisco")
            check(!File(directory, "index-v1.json").exists())
        }
        println("PASS local FILE stream reads station without writing a shared cache index")
    } finally {
        directory.deleteRecursively()
    }
}
