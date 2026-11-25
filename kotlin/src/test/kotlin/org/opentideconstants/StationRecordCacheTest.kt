package org.opentideconstants

import java.io.File
import java.security.MessageDigest

fun main(args: Array<String>) {
    val cache = Cache(File(args.single()))
    val lines = File("../conformance/fixtures/good/OTC_20991231.2.jsonl").readLines()
    val first = lines.first { it.contains("OTC-T-0001") }.toByteArray(Charsets.UTF_8)
    val second = lines.first { it.contains("OTC-T-0002") }.toByteArray(Charsets.UTF_8)
    fun digest(data: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
    val sha = digest(first)
    var acquisitions = 0
    val fetched = cache.stationRecord("20991231.2", sha, first.size, false) { acquisitions++; first }
    check(fetched.contentEquals(first) && acquisitions == 1)
    val record = File(cache.releaseDir("20991231.2"), "station-records/$sha.json")
    check(record.readBytes().contentEquals(first))
    val offline = cache.stationRecord("20991231.2", sha, first.size, true) { error("unexpected acquire") }
    check(offline.contentEquals(first) && acquisitions == 1)
    val missing = runCatching {
        cache.stationRecord("20991231.2", digest(second), second.size, true) { error("unexpected acquire") }
    }.exceptionOrNull()
    check(missing is OfflineException && missing.code == "offline_unavailable")
    println("PASS exact synthetic station bytes stored, reused offline, and uncached station fails offline")
}
