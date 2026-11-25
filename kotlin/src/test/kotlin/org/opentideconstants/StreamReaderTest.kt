package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    val client = OpenTideConstants.open(file = fixture.path, mode = Mode.STREAM)
    val release = client.release
    check(release.stationCount == 20)
    check(release.documents.isEmpty())
    check(release.stationSource != null)
    val expected = listOf(
        Triple("San Francisco", 37.8063, -122.4659),
        Triple("South San Francisco", 37.665, -122.38),
        Triple("Alameda", 37.772, -122.3)
    )
    expected.forEachIndexed { index, (name, latitude, longitude) ->
        val row = checkNotNull(release.stationDocument("OTC-T-000${index + 1}"))
        check(row["name"].requiredText() == name)
        check(row["lat"].optionalNumber() == latitude && row["lon"].optionalNumber() == longitude)
    }
    check(release.stationDocument("not-present") == null)
    OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER).use { eager ->
        check(eager.release.stationEntries.size == release.stationEntries.size)
        eager.release.stationEntries.zip(release.stationEntries).forEach { (left, right) ->
            check(left.id == right.id)
            check(indexValueMatches(left.summary["kind"], right.summary["kind"]))
            check(indexValueMatches(left.summary["sets"], right.summary["sets"]))
        }
    }
    client.close()
    check(runCatching { release.stationDocument("OTC-T-0001") }.exceptionOrNull() is FileException)
    for ((directory, expected) in listOf(
        "wrong-sha256" to ChecksumException::class.java,
        "format-major" to UnsupportedFormatException::class.java,
        "duplicate-station-id" to InvalidReleaseException::class.java
    )) {
        val path = File("../conformance/fixtures/bad/$directory/OTC_20991231.jsonl")
        val error = runCatching { OpenTideConstants.open(file = path.path, mode = Mode.STREAM).close() }.exceptionOrNull()
        check(expected.isInstance(error)) { "$directory: expected ${expected.simpleName}, got $error" }
    }
    println("PASS public stream open, three source station values, lazy storage and close")
}
