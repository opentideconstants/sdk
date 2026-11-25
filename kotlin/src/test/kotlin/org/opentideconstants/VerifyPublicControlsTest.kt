package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val valid = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    val client = OpenTideConstants.open(file = valid.path, mode = Mode.STREAM)
    client.close()
    check(runCatching { client.verify() }.exceptionOrNull() is FileException)
    val missing = File(args[0], "OTC_20991231.2.jsonl")
    OpenTideConstants.open(file = missing.path, mode = Mode.STREAM).use {
        check(runCatching { it.verify() }.exceptionOrNull() is ChecksumException)
    }
    OpenTideConstants.open(file = args[1], mode = Mode.STREAM).use {
        check(it.verify())
    }
    OpenTideConstants.open(cacheDir = args[2], offline = true, mode = Mode.STREAM).use {
        check(it.loadedFrom == LoadedFrom.CACHE)
        check(it.verify())
    }
    println("PASS closed, missing manifest, local BGZF and cached release controls")
}
