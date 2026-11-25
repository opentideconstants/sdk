package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val archive = File(args[1])
if (args[0] == "open") {
    OpenTideConstants.open(file = archive.path, mode = Mode.STREAM).use { }
    println("PASS public BGZF open")
    return@runBlocking
}
    if (args[0] == "public") {
        val fixture = JsonParser.parse(File("../tests/fixtures/good/OTC_20991231.2.json").readText()).objectValue()
        OpenTideConstants.open(file = archive.path, mode = Mode.STREAM).use { client ->
            for (id in listOf("OTC-T-0001", "OTC-T-0002", "OTC-T-0003")) {
                val expected = fixture["stations"].arrayValue().first { row -> row["station_id"].requiredText() == id }
                check(indexValueMatches(client.requireStation(id).raw, expected))
            }
        }
        println("PASS public BGZF station lookup: three complete shared-fixture records")
        return@runBlocking
    }
    val type = Class.forName("org.opentideconstants.Bgzf")
    val source = type.getDeclaredConstructor(File::class.java).newInstance(archive) as StationSource
    source.use {
        if (args[0] == "span") {
            val actual = it.read(args[2])
            val expected = Index.parse(File(args[3]).readBytes(), streamFull = true)
            check(indexValueMatches(actual, expected))
            println("PASS authenticated BGZF record equals the supplied original record")
            return@runBlocking
        }
        val fixture = JsonParser.parse(File("../tests/fixtures/good/OTC_20991231.2.json").readText()).objectValue()
        for (id in listOf("OTC-T-0001", "OTC-T-0002", "OTC-T-0003")) {
            val expected = fixture["stations"].arrayValue().first { row -> row["station_id"].requiredText() == id }
            check(indexValueMatches(it.read(id), expected))
        }
        check(it.read("unknown") === JsonValue.Null)
    }
    check(runCatching { source.read("OTC-T-0001") }.exceptionOrNull() is FileException)
    println("PASS authenticated BGZF source reads three complete shared-fixture stations and closes")
}
