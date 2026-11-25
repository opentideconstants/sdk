package org.opentideconstants

import java.io.RandomAccessFile
import java.io.File
import java.security.MessageDigest

fun main(args: Array<String>) {
    val bytes = RandomAccessFile(args[0], "r").use { file ->
        file.seek(args[1].toLong())
        ByteArray(args[2].toInt()).also { file.readFully(it) }
    }
    val projected = args[5] == "index"
    val row = Index.parse(bytes, forIndex = projected, streamFull = args[5] == "stream-full")
    check(row["station_id"].requiredText() == args[3])
    val sources = row["source_records"].arrayValue()
    check(sources.any { (it.objectValue().values["retained_datums"] != null) != projected })
    StationValidation.validate(row, JsonParser.parse(File(args[4]).readText()).objectValue())
    val summary = Index.project(row, args[1].toLong(), bytes.size, NameFold::fold)
    val digest = MessageDigest.getInstance("SHA-256").digest(CacheJson.encode(summary)).joinToString("") { "%02x".format(it) }
    val rawDigest = if (!projected) MessageDigest.getInstance("SHA-256").digest(CacheJson.encode(row)).joinToString("") { "%02x".format(it) } else "projected"
    val runtime = Runtime.getRuntime()
    println("PASS mode=${args[5]} source=${bytes.size} summary_sha256=$digest raw_sha256=$rawDigest heap_used=${runtime.totalMemory() - runtime.freeMemory()}")
}
