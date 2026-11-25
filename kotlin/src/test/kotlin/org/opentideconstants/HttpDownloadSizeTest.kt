package org.opentideconstants

import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

fun main(args: Array<String>) {
    val fixture = File("../conformance/fixtures/good/OTC_20991231.2.jsonl")
    val expected = fixture.readBytes()
    val hash = MessageDigest.getInstance("SHA-256").digest(expected).joinToString("") { "%02x".format(it) }
    val temp = Files.createTempFile("otc-download-", ".tmp").toFile()
    try {
        val url = args.single() + fixture.name
        val unknown = Http.download(url, 10.0, null, null, hash, temp)
        check(unknown == expected.size.toLong() && temp.readBytes().contentEquals(expected))
        println("PASS unknown length: measured=$unknown, source bytes and SHA match")
        val known = Http.download(url, 10.0, null, expected.size.toLong(), hash, temp)
        check(known == expected.size.toLong() && temp.readBytes().contentEquals(expected))
        println("PASS known length: measured=$known, source bytes and SHA match")
        check(runCatching { Http.download(url, 10.0, null, null, "0".repeat(64), temp) }.exceptionOrNull() is ChecksumException)
        check(runCatching { Http.download(url, 10.0, null, expected.size.toLong() - 1, hash, temp) }.exceptionOrNull() is ChecksumException)
        println("PASS unknown checksum and known length mismatches rejected")
    } finally {
        check(temp.delete())
    }
}
