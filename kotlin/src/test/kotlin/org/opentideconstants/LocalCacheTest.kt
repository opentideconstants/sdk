package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val root = File(args.single())
    val cache = Cache(root)
    check(cache.cachedReleases() == listOf("20991231.10", "20991231.2"))
    check(cache.releaseDir("20991231.2") == File(root, "v1/releases/20991231.2"))
    check(runCatching { cache.releaseDir("../other") }.exceptionOrNull() is InvalidReleaseException)
    check(ClientOptions.cacheRoot("/explicit", mapOf("OPENTIDECONSTANTS_CACHE_DIR" to "/environment"), "Dalvik", "/tmp", "/home/user", "Linux") == File("/explicit"))
    check(ClientOptions.cacheRoot(null, mapOf("OPENTIDECONSTANTS_CACHE_DIR" to "/environment"), "Dalvik", "/tmp", "/home/user", "Linux") == File("/environment"))
    check(ClientOptions.cacheRoot(null, emptyMap(), "Dalvik", "/tmp", "/home/user", "Linux") == File("/tmp/opentideconstants/v1"))
    check(ClientOptions.cacheRoot(null, mapOf("XDG_CACHE_HOME" to "/xdg"), "OpenJDK", "/tmp", "/home/user", "Linux") == File("/xdg/opentideconstants"))
    check(ClientOptions.cacheRoot(null, emptyMap(), "OpenJDK", "/tmp", "/home/user", "Mac OS X") == File("/home/user/Library/Caches/opentideconstants"))
    println("PASS Ruby reference receipts, counter order, path guard, and cache-root precedence")
}
