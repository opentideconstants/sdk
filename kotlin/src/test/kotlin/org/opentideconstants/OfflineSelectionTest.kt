package org.opentideconstants

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args.single()
    for (verifyOnOpen in listOf(false, true)) {
        val directory = Files.createTempDirectory("otc-offline-selection-").toFile()
        try {
            for (stamp in listOf("20991231", "20991231.2")) {
                OpenTideConstants.open(release = stamp, baseUrl = base, cacheDir = directory.path).use {
                    check(it.release.datestamp == stamp)
                }
            }
            val newest = File(directory, "v1/releases/20991231.2")
            val damaged = File(newest, "OTC_20991231.2.jsonl")
            damaged.writeText("truncated\n")
            var checked = 0
            val selected = OfflineSelection.newest(Cache(directory), verifyOnOpen,
                open = { stamp, _ -> runBlocking { OpenTideConstants.open(release = stamp, cacheDir = directory.path, offline = true) } },
                verify = { client -> checked++; check(client.verify()) })
            checkNotNull(selected).use { check(it.release.datestamp == "20991231") }
            check(checked == if (verifyOnOpen) 1 else 0)
            check(damaged.readText() == "truncated\n" && File(newest, ".verified").isFile)
            println("PASS real cached candidates verify=$verifyOnOpen: older release selected; original files and receipt retained")
        } finally {
            directory.deleteRecursively()
        }
    }
}
