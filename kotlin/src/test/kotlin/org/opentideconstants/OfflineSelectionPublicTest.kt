package org.opentideconstants

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args.single()
    val cache = Files.createTempDirectory("otc-offline-").toFile()
    try {
        for (stamp in listOf("20991231", "20991231.2")) {
            OpenTideConstants.open(release = stamp, baseUrl = base, cacheDir = cache.path).use {
                check(it.release.datestamp == stamp)
            }
        }
        File(cache, "v1/releases/20991231.2/OTC_20991231.2.jsonl").writeText("truncated\n")
        OpenTideConstants.open(baseUrl = base, cacheDir = cache.path, offline = true).use {
            check(it.release.datestamp == "20991231" && it.loadedFrom == LoadedFrom.CACHE)
            println("PASS public offline skips unusable newest cache and opens 20991231")
        }
    } finally {
        cache.deleteRecursively()
    }
}
