package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val url = args[0]
    val root = args[1]
    val majorUrl = args[2]
    val pinned = OpenTideConstants.open(release = "20991231.2", baseUrl = url, cacheDir = root, mode = Mode.STREAM)
    check(runCatching { pinned.update() }.exceptionOrNull() is PinnedReleaseException)
    pinned.close()
    val file = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    OpenTideConstants.open(file = file.path, mode = Mode.STREAM).use {
        check(runCatching { it.update() }.exceptionOrNull() is PinnedReleaseException)
    }
    OpenTideConstants.open(cacheDir = root, offline = true, mode = Mode.STREAM).use {
        check(runCatching { it.update() }.exceptionOrNull() is OfflineException)
    }
    OpenTideConstants.open(baseUrl = majorUrl, cacheDir = File(root, "major").path, mode = Mode.STREAM).use {
        check(it.release.datestamp == "20991231.2")
        check(it.checkForUpdate() == null)
        check(it.newerFormatMajor == 2L)
        val result = it.update()
        check(!result.updated && result.from == "20991231.2" && result.to == "20991231.2")
    }
    println("PASS pinned, file, offline, newer-major and no-change update cases")
}
