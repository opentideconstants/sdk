package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args[0]
    val cache = args[1]
    val destination = File(args[2])
    val mode = args.getOrNull(3) ?: "online"
    val source = if (mode == "bgzf" || mode == "bgzf-offline") File(args[4]) else File("../conformance/fixtures/good")
    val format = when (mode) { "json" -> Format.JSON; "gzip" -> Format.JSON_GZ; else -> Format.JSONL }
    val online = OpenTideConstants.open(baseUrl = base, cacheDir = cache)
    val client = if (mode == "offline" || mode == "bgzf-offline") {
        online.close()
        OpenTideConstants.open(baseUrl = base, cacheDir = cache, offline = true)
    } else online
    client.use {
        if (mode == "conflict") {
            check(destination.mkdirs())
            val original = File("../conformance/fixtures/fold/OTC_20991231.2.jsonl").readBytes()
            val existing = File(destination, "OTC_20991231.2.jsonl")
            existing.writeBytes(original)
            check(runCatching { client.download(to = destination.path) }.exceptionOrNull() is FileExistsException)
            check(existing.readBytes().contentEquals(original) && destination.listFiles()!!.size == 1)
        }
        if (mode == "bgzf-offline") {
            check(runCatching { client.download(to = destination.path) }.exceptionOrNull() is OfflineException)
            println("PASS public bgzf offline download rejects uncached archive")
            return@runBlocking
        }
        val stamp = if (mode == "pinned-old") "20991231" else "20991231.2"
        val selected = if (mode == "pinned" || mode == "pinned-old") stamp else "latest"
        val files = client.download(release = selected, to = destination.path, formats = listOf(format), overwrite = mode == "conflict")
        val names = if (mode == "bgzf") listOf("OTC_20991231.2.jsonl.gz", "OTC_20991231.2.station-index.json.gz",
            "OTC_20991231.2.index-v1.json.gz", "OTC_20991231.2.jsonl.gz.gzi", "OTC_20991231.2.meta.json", "OTC_20991231.2.sha256")
        else listOf("OTC_${stamp}.${format.value}", "OTC_${stamp}.meta.json", "OTC_${stamp}.sha256")
        check(files.map { File(it).name } == names)
        for (name in names) check(File(destination, name).readBytes().contentEquals(File(source, name).readBytes()))
        check(client.download(release = selected, to = destination.path, formats = listOf(format)).isEmpty())
        println("PASS public $mode download: exact fixture bytes and identical-file reuse")
    }
}
