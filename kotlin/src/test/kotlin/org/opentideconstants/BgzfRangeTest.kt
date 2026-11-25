package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val archive = File(args[0])
    val url = args[1]
    val source = Class.forName("org.opentideconstants.Bgzf")
        .getDeclaredConstructor(File::class.java, String::class.java, Double::class.javaPrimitiveType, String::class.java, String::class.java, String::class.java)
        .newInstance(archive, url, 10.0, null, null, null) as StationSource
    source.use {
        val fixture = JsonParser.parse(File("../tests/fixtures/good/OTC_20991231.2.json").readText()).objectValue()
        for (id in listOf("OTC-T-0001", "OTC-T-0002", "OTC-T-0003")) {
            val expected = fixture["stations"].arrayValue().first { row -> row["station_id"].requiredText() == id }
            check(indexValueMatches(source.read(id), expected))
        }
        check(source.read("unknown") === JsonValue.Null)
    }
    check(runCatching { source.read("OTC-T-0001") }.exceptionOrNull() is FileException)
    println("PASS remote BGZF range reads three complete shared-fixture records")
}
