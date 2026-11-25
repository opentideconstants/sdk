package org.opentideconstants

import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.json")
    val document = JsonParser.parse(fixture.readText()) as JsonValue.Object
    val metadata = document.values["release"] as JsonValue.Object
    check((metadata.values["datestamp"] as JsonValue.Text).value == "20991231.2")
    val stations = document.values["stations"] as JsonValue.Array
    check(stations.values.size == 22)
    println("PASS real JSON fixture parsed")

    val client = OpenTideConstants.open(file = fixture.path, mode = Mode.EAGER)
    val release = client.release
    check(client.loadedFrom == LoadedFrom.FILE)
    check(client.lastError == null && client.newerFormatMajor == null)
    check(release.datestamp == "20991231.2")
    check(release.formatVersion == "1.0")
    check(release.stationCount == 20 && release.tombstoneCount == 2)
    check(release.sourceVersions["noaa"] == "20991231")
    check(release.conventions.map { it.conventionId } == listOf("otc-greenwich-v1", "kartverket-utc1-v1", "noaa-greenwich-v1"))
    check(release.licences.first().licenceId == "noaa")
    check(release.files.single { it.name == fixture.name }.sha256 == "c5f783e44d9de259d1e2a88734668de19399f53b9b5693db86fdd6101d8744cd")
    check(release.files.single { it.name == fixture.name }.size == fixture.length())
    println("PASS public eager JSON open with actual metadata and checksum")
    client.close()
    client.close()
    check(release.datestamp == "20991231.2")
    val closed = runCatching { release.stationCount }.exceptionOrNull()
    check(closed is FileException)
    println("PASS close is idempotent; retained metadata survives; live count rejects closed release")
    eagerFormats()
}

private suspend fun eagerFormats() {
    var failures = 0
    suspend fun case(name: String, body: suspend () -> Unit) {
        try {
            body()
            println("PASS $name")
        } catch (error: Exception) {
            failures++
            println("FAIL $name: ${error.javaClass.simpleName}: ${error.message}")
        }
    }
    for (extension in listOf("json", "json.gz", "jsonl")) {
        case("public eager $extension metadata and file digests") {
            val path = fixture("good", "20991231.2", extension)
            OpenTideConstants.open(file = path.path, mode = Mode.EAGER).use { client ->
                val release = client.release
                check(client.loadedFrom == LoadedFrom.FILE)
                check(release.datestamp == "20991231.2" && release.formatVersion == "1.0")
                check(release.stationCount == 20 && release.tombstoneCount == 2)
                check(release.sourceVersions["noaa"] == "20991231")
                check(release.files.map { it.name } == release.files.map { it.name }.sorted())
                check(release.files.size == 4)
                for (info in release.files) {
                    val file = File(path.parentFile, info.name)
                    check(info.url == null && info.size == file.length())
                    check(info.sha256 == sha256(file))
                }
            }
        }
        case("public eager $extension unverified copy") {
            withFixtureCopy(extension) { path ->
                OpenTideConstants.open(file = path.path, mode = Mode.EAGER).use { client ->
                    check(client.loadedFrom == LoadedFrom.FILE_UNVERIFIED)
                    check(client.release.stationCount == 20)
                    val expected = if (extension == "jsonl") listOf(path.name, "OTC_20991231.2.meta.json") else listOf(path.name)
                    check(client.release.files.map { it.name } == expected.sorted())
                    check(client.release.files.all { it.sha256 == null && it.url == null && it.size != null })
                }
            }
        }
        case("public eager $extension tolerant values metadata") {
            OpenTideConstants.open(file = fixture("values", "20991231.2", extension).path, mode = Mode.EAGER).use { client ->
                check(client.release.created == Instant.ofEpochSecond(4102358400))
                check(client.release.datestamp == "20991231.2")
            }
        }
        case("public eager $extension format minor") {
            OpenTideConstants.open(file = fixture("bad/format-minor", "20991231", extension).path, mode = Mode.EAGER).use { client ->
                check(client.release.formatVersion == "1.1")
                check(client.release.stationCount == 20)
            }
        }
        for ((directory, expected) in listOf(
            "wrong-sha256" to ChecksumException::class.java,
            "sha256-no-json-row" to if (extension == "jsonl") null else ChecksumException::class.java,
            "truncated" to ChecksumException::class.java,
            "invalid-utf8" to InvalidReleaseException::class.java,
            "format-major" to UnsupportedFormatException::class.java,
            "format-version-malformed" to InvalidReleaseException::class.java,
            "min-reader" to ReaderTooOldException::class.java,
            "min-reader-malformed" to InvalidReleaseException::class.java,
            "created-not-string" to InvalidReleaseException::class.java,
            "created-impossible" to InvalidReleaseException::class.java,
            "created-leap-second" to InvalidReleaseException::class.java,
            "created-out-of-range" to InvalidReleaseException::class.java,
            "source-versions-not-object" to InvalidReleaseException::class.java,
            "source-version-number" to InvalidReleaseException::class.java,
            "source-version-null" to InvalidReleaseException::class.java,
            "duplicate-convention-id" to InvalidReleaseException::class.java,
            "duplicate-licence-id" to InvalidReleaseException::class.java,
            "duplicate-station-id" to InvalidReleaseException::class.java,
            "licence-commercial-use-missing" to InvalidReleaseException::class.java,
            "licence-nc-no-restriction" to InvalidReleaseException::class.java,
            "licence-nc-no-terms-url" to InvalidReleaseException::class.java,
            "licence-nc-no-spdx" to InvalidReleaseException::class.java,
            "licence-restriction-null" to InvalidReleaseException::class.java,
            "licence-terms-url-null" to InvalidReleaseException::class.java
        )) {
            if (expected == null) continue
            case("public eager $extension rejects $directory") {
                expectOpenError(fixture("bad/$directory", "20991231", extension), Mode.EAGER, expected)
            }
        }
    }
    case("public eager JSONL ASCII blank lines") {
        OpenTideConstants.open(file = fixture("bad/blank-lines", "20991231", "jsonl").path, mode = Mode.EAGER).use {
            check(it.release.stationCount == 20)
        }
    }
    for (directory in listOf("blank-line-nbsp", "blank-line-nul")) {
        case("public eager JSONL rejects $directory") {
            expectOpenError(fixture("bad/$directory", "20991231", "jsonl"), Mode.EAGER, InvalidReleaseException::class.java)
        }
    }
    for (extension in listOf("json", "json.gz", "jsonl")) {
        case("public eager missing $extension reports data path first") {
            val path = fixture("good", "20991231.9", extension)
            val error = expectOpenError(path, Mode.EAGER, FileException::class.java)
            check(error.fields["path"] == path.path)
        }
    }
    case("public eager JSONL missing metadata reports metadata path") {
        withFixtureCopy("jsonl", includeMeta = false) { path ->
            val error = expectOpenError(path, Mode.EAGER, FileException::class.java)
            check(error.fields["path"] == File(path.parentFile, "OTC_20991231.2.meta.json").path)
        }
    }
    for (extension in listOf("json", "json.gz")) {
        case("stream $extension rejects legacy format before missing path") {
            expectOpenError(fixture("good", "20991231.9", extension), Mode.STREAM, InvalidArgumentException::class.java)
        }
    }
    case("eager BGZF rejects mode without eager fallback") {
        expectOpenError(fixture("good", "20991231.2", "jsonl.gz"), Mode.EAGER, InvalidArgumentException::class.java)
    }
    case("stream JSONL opens") {
        OpenTideConstants.open(file = fixture("good", "20991231.2", "jsonl").path).use {
            check(it.release.stationCount == 20)
        }
    }
    check(failures == 0) { "$failures eager reader cases failed" }
}

private fun fixture(directory: String, stamp: String, extension: String) =
    File("../conformance/fixtures/$directory/OTC_$stamp.$extension")

private fun sha256(file: File) = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }

private suspend fun withFixtureCopy(extension: String, includeMeta: Boolean = true, body: suspend (File) -> Unit) {
    val directory = Files.createTempDirectory("local-reader-").toFile()
    try {
        val source = fixture("good", "20991231.2", extension)
        val target = source.copyTo(File(directory, source.name))
        if (extension == "jsonl" && includeMeta) {
            val meta = fixture("good", "20991231.2", "meta.json")
            meta.copyTo(File(directory, meta.name))
        }
        body(target)
    } finally {
        check(directory.deleteRecursively())
    }
}

private suspend fun expectOpenError(path: File, mode: Mode, expected: Class<out OpenTideConstantsException>): OpenTideConstantsException {
    val error = runCatching { OpenTideConstants.open(file = path.path, mode = mode).use { } }.exceptionOrNull()
    check(error is OpenTideConstantsException && expected.isInstance(error)) {
        "expected ${expected.simpleName}; got ${error?.javaClass?.simpleName ?: "success"}"
    }
    return error
}
