package org.opentideconstants

import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val good = args[0]
    val failing = args[1]
    val scratch = Files.createTempDirectory("otc-offline-public-").toFile()
    var failures = 0
    suspend fun case(name: String, body: suspend () -> Unit) {
        val result = runCatching { body() }
        println("${if (result.isSuccess) "PASS" else "FAIL"} $name: ${result.exceptionOrNull()?.javaClass?.simpleName}: ${result.exceptionOrNull()?.message}")
        if (result.isFailure) failures++
    }
    suspend fun populate(dir: File) {
        for (stamp in listOf("20991231", "20991231.2")) {
            OpenTideConstants.open(release = stamp, baseUrl = good, cacheDir = dir.path).use { check(it.release.datestamp == stamp) }
        }
    }
    try {
        val cache = File(scratch, "offline")
        populate(cache)
        case("valid offline latest and auto-update") {
            OpenTideConstants.open(baseUrl = good, cacheDir = cache.path, offline = true, autoUpdate = true, updateInterval = 3600.0).use {
                check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.CACHE)
            }
        }
        case("valid online pinned uses cache") {
            OpenTideConstants.open(release = "20991231.2", baseUrl = good, cacheDir = cache.path).use {
                check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.CACHE)
            }
        }
        case("valid pinned cache needs no server") {
            OpenTideConstants.open(release = "20991231.2", baseUrl = failing, cacheDir = cache.path).use {
                check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.CACHE)
            }
        }
        case("cached eager JSONL works with either verification setting") {
            for (verify in listOf(false, true)) {
                OpenTideConstants.open(release = "20991231.2", cacheDir = cache.path, offline = true,
                    mode = Mode.EAGER, verifyOnOpen = verify).use {
                    check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.CACHE)
                    check(it.release.files.any { file -> file.name == "OTC_20991231.2.jsonl" })
                }
            }
        }
        for (verify in listOf(false, true)) {
            case("online eager native cache opens with zero transport (verify=$verify)") {
                val cacheRelease = File(cache, "v1/releases/20991231.2")
                check(!File(cacheRelease, "OTC_20991231.2.json").exists())
                ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { tripwire ->
                    val result = runCatching {
                        OpenTideConstants.open(release = "20991231.2", baseUrl = "http://127.0.0.1:${tripwire.localPort}/",
                            cacheDir = cache.path, mode = Mode.EAGER, timeout = 0.25, onNetworkError = OnNetworkError.RAISE,
                            verifyOnOpen = verify).use { client ->
                            check(client.release.datestamp == "20991231.2" && client.loadedFrom == LoadedFrom.CACHE)
                            check(client.release.files.any { it.name == "OTC_20991231.2.jsonl" })
                        }
                    }
                    tripwire.soTimeout = 100
                    val connected = try {
                        tripwire.accept().use { true }
                    } catch (_: SocketTimeoutException) {
                        false
                    }
                    check(!connected) { "warm eager cache opened a network connection: ${result.exceptionOrNull()?.message}" }
                    result.getOrThrow()
                }
                check(!File(cacheRelease, "OTC_20991231.2.json").exists())
            }
        }
        case("wrong exact pin cannot use the populated cache") {
            val offlineError = runCatching {
                OpenTideConstants.open(release = "20991231.3", cacheDir = cache.path, offline = true, mode = Mode.EAGER).use {}
            }.exceptionOrNull()
            check(offlineError is OfflineException)
            val onlineError = runCatching {
                OpenTideConstants.open(release = "20991231.3", baseUrl = failing, cacheDir = cache.path, mode = Mode.EAGER, timeout = 0.25).use {}
            }.exceptionOrNull()
            check(onlineError is NetworkException)
        }
        val damaged = File(cache, "v1/releases/20991231.2/OTC_20991231.2.jsonl")
        val receipt = File(damaged.parentFile, ".verified")
        damaged.writeText("truncated\n")
        case("offline newest corrupt uses older") {
            OpenTideConstants.open(baseUrl = good, cacheDir = cache.path, offline = true).use {
                check(it.release.datestamp == "20991231" && it.loadedFrom == LoadedFrom.CACHE)
            }
            check(receipt.isFile && damaged.readText() == "truncated\n")
        }
        case("pinned corrupt stays pinned") {
            check(runCatching { OpenTideConstants.open(release = "20991231.2", cacheDir = cache.path, offline = true) }.exceptionOrNull() is ChecksumException)
        }
        val missingManifest = File(scratch, "missing-manifest")
        populate(missingManifest)
        val manifest = File(missingManifest, "v1/releases/20991231.2/OTC_20991231.2.sha256")
        check(manifest.delete())
        case("missing manifest without verification uses latest") {
            OpenTideConstants.open(cacheDir = missingManifest.path, offline = true).use {
                check(it.release.datestamp == "20991231.2")
            }
        }
        case("missing manifest pinned uses cached release") {
            OpenTideConstants.open(release = "20991231.2", cacheDir = missingManifest.path, offline = true).use {
                check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.CACHE)
            }
            check(!manifest.exists() && File(manifest.parentFile, ".verified").isFile)
        }
        val bitrot = File(scratch, "bitrot")
        populate(bitrot)
        val bitrotFile = File(bitrot, "v1/releases/20991231.2/OTC_20991231.2.jsonl")
        val bytes = bitrotFile.readBytes()
        bytes[100] = (bytes[100].toInt() xor 1).toByte()
        bitrotFile.writeBytes(bytes)
        case("pinned eager verification rejects same-size native corruption") {
            val error = runCatching {
                OpenTideConstants.open(release = "20991231.2", cacheDir = bitrot.path, offline = true,
                    mode = Mode.EAGER, verifyOnOpen = true).use {}
            }.exceptionOrNull()
            check(error is ChecksumException && error.message?.contains("checksum mismatch") == true)
        }
        case("network error verifies and uses older") {
            OpenTideConstants.open(baseUrl = failing, cacheDir = bitrot.path, timeout = 0.25, verifyOnOpen = true).use {
                check(it.release.datestamp == "20991231" && it.loadedFrom == LoadedFrom.CACHE_AFTER_ERROR && it.lastError is NetworkException)
            }
            check(File(bitrotFile.parentFile, ".verified").isFile && bitrotFile.readBytes().contentEquals(bytes))
        }
        case("online damaged cache recovers and retains prior copy") {
            val oldReceipt = File(bitrotFile.parentFile, ".verified").readBytes()
            OpenTideConstants.open(release = "20991231.2", baseUrl = good, cacheDir = bitrot.path, verifyOnOpen = true).use {
                check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.DOWNLOAD)
            }
            val backups = bitrotFile.parentFile.listFiles()?.filter { it.name.startsWith(".recovery-") } ?: emptyList()
            check(backups.any { File(it, bitrotFile.name).readBytes().contentEquals(bytes) && File(it, ".verified").readBytes().contentEquals(oldReceipt) })
        }
        case("local FILE control") {
            for (verify in listOf(false, true)) {
                OpenTideConstants.open(file = "../conformance/fixtures/good/OTC_20991231.2.json", mode = Mode.EAGER, verifyOnOpen = verify).use {
                    check(it.release.datestamp == "20991231.2" && it.loadedFrom == LoadedFrom.FILE)
                }
            }
        }
    } finally {
        scratch.deleteRecursively()
    }
    check(failures == 0) { "$failures public offline cases failed" }
}
