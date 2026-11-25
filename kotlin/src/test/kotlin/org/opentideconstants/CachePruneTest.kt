package org.opentideconstants

import java.io.File
import java.security.MessageDigest

fun main(args: Array<String>) {
    val root = File(args[0])
    val cache = Cache(root)
    val newer = File(cache.releaseDir("20991231.10"), ".verified")
    val receipt = MessageDigest.getInstance("SHA-256").digest(newer.readBytes()).toList()
    if (args[1] == "partial") {
        check(cache.prune(2, null).isEmpty())
        check(!cache.releaseDir("20991230").exists())
        check(cache.releaseDir("20991229").isDirectory)
        check(cache.cachedReleases() == listOf("20991231.10", "20991231.2"))
        println("PASS stale partial removed; fresh partial and verified receipts retained")
    } else if (args[1] == "protected") {
        check(cache.prune(1, "20991231.2").isEmpty())
        check(cache.cachedReleases() == listOf("20991231.10", "20991231.2"))
        check(runCatching { cache.prune(-1, null) }.exceptionOrNull() is InvalidArgumentException)
        println("PASS protected release retained and negative keep rejected")
    } else if (args[1] == "locked") {
        check(cache.prune(1, null).isEmpty())
        check(cache.cachedReleases() == listOf("20991231.10", "20991231.2"))
        println("PASS reference SDK fresh lock protects older release")
    } else {
        check(cache.prune(1, null) == listOf("20991231.2"))
        check(cache.cachedReleases() == listOf("20991231.10"))
        check(MessageDigest.getInstance("SHA-256").digest(newer.readBytes()).toList() == receipt)
        println("PASS older release pruned; newer reference receipt unchanged")
    }
}
