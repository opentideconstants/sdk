package org.opentideconstants

import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.NotDirectoryException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.net.InetAddress
import java.util.UUID

/** Shared v1 release receipts, publication, and cross-SDK locking. */
internal class Cache(val root: File) {
    private val stampPattern = Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?")
    private val versionPattern = Regex("(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)")
    private val hashPattern = Regex("[a-fA-F0-9]{64}")
    val base: File = File(root, "v1")

    fun releaseDir(stamp: String): File {
        if (!stampPattern.matches(stamp)) throw InvalidReleaseException("invalid datestamp")
        return File(File(base, "releases"), stamp)
    }

    fun cachedReleases(): List<String> {
        val directory = File(base, "releases").toPath()
        val names = try {
            Files.newDirectoryStream(directory).use { entries ->
                entries.map { it.fileName.toString() }.filter { stampPattern.matches(it) && verified(it) != null }
            }
        } catch (_: NoSuchFileException) {
            return emptyList()
        } catch (_: NotDirectoryException) {
            return emptyList()
        } catch (error: IOException) {
            throw CacheException("cannot list $directory", cause = error)
        }
        return immutableList(names.sortedWith(Comparator { left, right ->
            val dates = right.substringBefore('.').compareTo(left.substringBefore('.'))
            if (dates != 0) dates else right.substringAfter('.', "1").toLong().compareTo(left.substringAfter('.', "1").toLong())
        }))
    }

    fun verified(stamp: String): JsonValue.Object? {
        val path = File(releaseDir(stamp), ".verified").toPath()
        val bytes = try {
            Files.readAllBytes(path)
        } catch (_: NoSuchFileException) {
            return null
        } catch (_: NotDirectoryException) {
            return null
        } catch (error: IOException) {
            throw CacheException("cannot read $path", cause = error)
        }
        val text = try {
            Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        val document = try { JsonParser.parse(text) as? JsonValue.Object } catch (_: IllegalArgumentException) { null } ?: return null
        if (!validTree(document, 1)) return null
        val files = document["files"] as? JsonValue.Object ?: return null
        for (row in files.values.values) {
            if (row !is JsonValue.Object) return null
            val size = when (val value = row["size"]) {
                is JsonValue.Integer -> value.value.toDouble()
                is JsonValue.Number -> value.value
                else -> return null
            }
            if (!size.isFinite() || size < 0 || size > 9007199254740991.0 || size % 1.0 != 0.0) return null
            if (row["url"] !== JsonValue.Null && row["url"] !is JsonValue.Text) return null
            if (row["sha256"] !== JsonValue.Null && ((row["sha256"] as? JsonValue.Text)?.value?.matches(hashPattern) != true)) return null
        }
        val docStamp = document["datestamp"]
        if (docStamp !== JsonValue.Null && (docStamp as? JsonValue.Text)?.value != stamp) return null
        for (key in listOf("format_version", "min_reader_version")) {
            val value = document[key]
            if (value !== JsonValue.Null && ((value as? JsonValue.Text)?.value?.matches(versionPattern) != true)) return null
        }
        for (key in listOf("zenodo_version_doi", "verified_at", "by")) {
            if (document[key] !== JsonValue.Null && document[key] !is JsonValue.Text) return null
        }
        return document
    }

    /** Prune verified releases under the shared nonblocking per-release lock. */
    fun prune(keep: Long, protectedStamp: String?): List<String> {
        if (keep < 0) throw InvalidArgumentException("keep must be nonnegative")
        val removed = mutableListOf<String>()
        for ((index, stamp) in cachedReleases().withIndex()) {
            if (index.toLong() < keep || stamp == protectedStamp) continue
            try {
                if (removeRelease(stamp)) removed.add(stamp)
            } catch (error: CacheException) {
                throw CacheException(error.message ?: "cannot prune release", mapOf("removed" to immutableList(removed)), error)
            }
        }
        val directory = File(base, "releases").toPath()
        try {
            Files.newDirectoryStream(directory).use { entries ->
                for (entry in entries) {
                    val stamp = entry.fileName.toString()
                    if (!stampPattern.matches(stamp) || stamp == protectedStamp) continue
                    try { if (verified(stamp) == null) removeRelease(stamp, partial = true) } catch (_: CacheException) { }
                }
            }
        } catch (_: IOException) { }
        return immutableList(removed)
    }

    /** Whether the record with this content hash is in the cache (not whether it is intact; stationRecord checks that). */
    fun hasStationRecord(stamp: String, sha256: String): Boolean =
        Regex("[0-9a-f]{64}").matches(sha256) && File(releaseDir(stamp), "station-records/$sha256.json").isFile

    /** Retrieve one authenticated station record, caching it under its content hash. */
    fun stationRecord(stamp: String, sha256: String, length: Int, offline: Boolean, acquire: () -> ByteArray): ByteArray {
        if (!Regex("[0-9a-f]{64}").matches(sha256) || length <= 0) throw InvalidReleaseException("invalid station record identity")
        val path = File(releaseDir(stamp), "station-records/$sha256.json")
        fun cached(): ByteArray? {
            val input = try {
                Files.newInputStream(path.toPath())
            } catch (_: NoSuchFileException) {
                return null
            } catch (_: NotDirectoryException) {
                return null
            } catch (error: IOException) {
                throw FileException("cannot read $path", mapOf("path" to path.path), error)
            }
            val bytes = ByteArray(length)
            try {
                input.use { stream ->
                    var count = 0
                    while (count < length) {
                        val read = stream.read(bytes, count, length - count)
                        if (read < 0) throw ChecksumException("cached station record size mismatch", mapOf("file" to path.path))
                        if (read > 0) count += read
                    }
                    if (stream.read() != -1) throw ChecksumException("cached station record size mismatch", mapOf("file" to path.path))
                }
            } catch (error: IOException) {
                throw FileException("cannot read $path", mapOf("path" to path.path), error)
            }
            if (stationDigest(bytes) != sha256) throw ChecksumException("cached station record checksum mismatch", mapOf("file" to path.path))
            return bytes
        }
        fun cachedOrMissing(): ByteArray? = try {
            cached()
        } catch (error: ChecksumException) {
            if (offline) throw error
            null
        }
        cachedOrMissing()?.let { return it }
        if (offline) throw OfflineException("station record is not cached")
        return withReleaseLock(stamp) {
            cachedOrMissing() ?: acquire().also { bytes ->
                if (bytes.size != length || stationDigest(bytes) != sha256) throw ChecksumException("station record checksum mismatch")
                atomicWrite(path, bytes)
            }
        }
    }

    private fun stationDigest(bytes: ByteArray): String =
        java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    /** Atomically publish bytes in the destination directory with a durable temporary file. */
    fun atomicWrite(file: File, bytes: ByteArray) {
        val parent = file.absoluteFile.parentFile.toPath()
        var temporary: java.nio.file.Path? = null
        try {
            Files.createDirectories(parent)
            temporary = Files.createTempFile(parent, ".tmp-", "")
            java.io.FileOutputStream(temporary.toFile()).use { output ->
                output.write(bytes)
                output.fd.sync()
            }
            atomicPublish(temporary.toFile(), file)
        } catch (error: IOException) {
            throw CacheException("cannot write $file", cause = error)
        } finally {
            try { temporary?.let { Files.deleteIfExists(it) } } catch (_: IOException) { }
        }
    }

    /** Publish an already-streamed sibling without loading its bytes into memory. */
    fun atomicPublish(temporary: File, destination: File) {
        val source = temporary.absoluteFile.toPath().normalize()
        val target = destination.absoluteFile.toPath().normalize()
        if (source == target || source.parent != target.parent) throw InvalidArgumentException("temporary file must be a sibling")
        try {
            java.io.RandomAccessFile(source.toFile(), "rw").use { it.fd.sync() }
            Files.move(source, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (error: IOException) {
            throw CacheException("cannot publish $destination", cause = error)
        }
    }

    internal data class Pointer(val bytes: ByteArray, val etag: String?)

    private fun pointerPath(name: String): File {
        if (name !in setOf("OTC_index.json", "OTC_latest.json", "OTC_latest-f1.json")) {
            throw InvalidArgumentException("invalid pointer filename")
        }
        return File(File(base, "pointer"), name)
    }

    fun readPointer(name: String): Pointer? {
        val path = pointerPath(name)
        fun read(file: File): ByteArray? = try {
            Files.readAllBytes(file.toPath())
        } catch (_: NoSuchFileException) {
            null
        } catch (_: NotDirectoryException) {
            null
        } catch (error: IOException) {
            throw CacheException("cannot read $file", cause = error)
        }
        val tagPath = File(path.path + ".etag")
        val before = read(tagPath)
        val body = read(path) ?: return null
        val after = read(tagPath)
        val tag = if (before != null && after != null && before.contentEquals(after) && before.size in 1..256 &&
            before.all { (it.toInt() and 255) in 32..126 }) String(before, Charsets.US_ASCII) else null
        return Pointer(body, tag)
    }

    fun writePointer(name: String, bytes: ByteArray, etag: String?) {
        val path = pointerPath(name)
        val directory = path.parentFile.toPath()
        try { Files.createDirectories(directory) } catch (error: IOException) { throw CacheException("cannot create $directory", cause = error) }
        withLock(directory, true) { check ->
            check()
            val tagPath = File(path.path + ".etag")
            try { Files.deleteIfExists(tagPath.toPath()) } catch (error: IOException) { throw CacheException("cannot remove $tagPath", cause = error) }
            atomicWrite(path, bytes)
            val tag = etag?.toByteArray(Charsets.UTF_8)
            if (tag != null && tag.size in 1..256 && tag.all { (it.toInt() and 255) in 32..126 }) atomicWrite(tagPath, tag)
            check()
        }
    }

    /** Hold the shared release lock throughout a writer's operation. */
    fun <T> withReleaseLock(stamp: String, block: () -> T): T {
        val directory = releaseDir(stamp).toPath()
        try { Files.createDirectories(directory) } catch (error: IOException) { throw CacheException("cannot create $directory", cause = error) }
        val values = mutableListOf<T>()
        withLock(directory, true) { check ->
            check()
            values.add(block())
            check()
        }
        return values.single()
    }

    private fun removeRelease(stamp: String, partial: Boolean = false): Boolean {
        val directory = releaseDir(stamp).toPath()
        if (!Files.isDirectory(directory, LinkOption.NOFOLLOW_LINKS)) return !Files.exists(directory, LinkOption.NOFOLLOW_LINKS)
        val original = if (partial) try {
            Files.readAttributes(directory, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        } catch (_: IOException) { return false } else null
        if (original != null && (original.fileKey() == null || System.currentTimeMillis() - original.lastModifiedTime().toMillis() <= 120000)) return false
        var removed = false
        val taken = withLock(directory, false) { check ->
            check()
            if (original != null) {
                val current = Files.readAttributes(directory, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                if (!current.isDirectory || current.fileKey() != original.fileKey() || verified(stamp) != null ||
                    System.currentTimeMillis() - original.lastModifiedTime().toMillis() <= 120000) return@withLock
            }
            Files.deleteIfExists(directory.resolve(".verified"))
            Files.newDirectoryStream(directory).use { children ->
                for (child in children) {
                    if (child.fileName.toString() == ".lock") continue
                    check()
                    deleteTree(child.toFile(), check)
                }
            }
            removed = true
        }
        if (!taken || !removed) return false
        try { Files.deleteIfExists(directory) } catch (_: java.nio.file.DirectoryNotEmptyException) { }
        catch (_: NoSuchFileException) { }
        catch (error: IOException) { throw CacheException("cannot remove $directory", cause = error) }
        return true
    }

    private fun withLock(directory: java.nio.file.Path, wait: Boolean, block: (() -> Unit) -> Unit): Boolean {
        val lock = directory.resolve(".lock")
        val start = System.nanoTime()
        var retry = false
        while (true) {
            try {
                Files.createDirectory(lock)
                break
            } catch (_: FileAlreadyExistsException) {
                val waited = System.nanoTime() - start >= 120_000_000_000L
                if ((!wait || waited) && staleLock(lock.toFile())) {
                    if (!wait && retry) return false
                    try { deleteTree(lock.toFile()) } catch (error: IOException) { throw CacheException("cannot remove stale lock $lock", cause = error) }
                    retry = true
                    continue
                }
                if (!wait) return false
                Thread.sleep(500)
            } catch (error: IOException) {
                throw CacheException("cannot take lock $lock", cause = error)
            }
        }
        val identity = try {
            Files.readAttributes(lock, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS).fileKey()
                ?: throw IOException("lock identity unavailable")
        } catch (error: IOException) {
            try { Files.deleteIfExists(lock) } catch (_: IOException) { }
            throw CacheException("cannot inspect cache lock $lock", cause = error)
        }
        val token = UUID.randomUUID().toString()
        var ownerWritten = false
        val owner = lock.resolve("owner.json")
        try {
            val pid = processId()
            val host = if (System.getProperty("java.vm.name") == "Dalvik") {
                try {
                    val info = Class.forName("android.system.Os").getMethod("uname").invoke(null)
                    (info.javaClass.getField("nodename").get(info) as? String)?.takeIf { it.isNotEmpty() }
                        ?: throw IOException("kernel hostname is empty")
                } catch (error: ReflectiveOperationException) {
                    throw IOException("cannot read kernel hostname", error)
                }
            } else InetAddress.getLocalHost().hostName
            val details = JsonValue.Object(mapOf(
                "pid" to JsonValue.Integer(pid), "host" to JsonValue.Text(host),
                "sdk" to JsonValue.Text("opentideconstants-kotlin/0.1.1"),
                "started_at" to JsonValue.Text(Instant.now().toString()), "token" to JsonValue.Text(token)
            ))
            Files.write(owner, CacheJson.encode(details))
            ownerWritten = true
            val heartbeat = Thread {
                while (!Thread.currentThread().isInterrupted) {
                    try { Thread.sleep(30000) } catch (_: InterruptedException) { Thread.currentThread().interrupt(); break }
                    try {
                        if (!heartbeatOwns(owner.toFile(), token, identity)) break
                        val current = JsonParser.parse(owner.toFile().readText()).objectValue()
                        val next = JsonValue.Object(current.values + ("started_at" to JsonValue.Text(Instant.now().toString())))
                        val tmp = lock.resolve(".tmp-${UUID.randomUUID()}")
                        try {
                            java.io.FileOutputStream(tmp.toFile()).use { output -> output.write(CacheJson.encode(next)); output.fd.sync() }
                            if (!heartbeatOwns(owner.toFile(), token, identity)) break
                            Files.move(tmp, owner, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
                            if (!heartbeatOwns(owner.toFile(), token, identity)) break
                            Files.setLastModifiedTime(lock, java.nio.file.attribute.FileTime.fromMillis(System.currentTimeMillis()))
                        } finally { Files.deleteIfExists(tmp) }
                    } catch (_: Exception) {
                        // A transient failure is retried on the next heartbeat while ownership remains.
                    }
                }
            }
            heartbeat.isDaemon = true
            heartbeat.start()
            try {
                block { if (!owns(owner.toFile(), token, identity)) throw CacheException("cache lock ownership lost") }
            } finally {
                heartbeat.interrupt()
                heartbeat.join()
            }
        } catch (error: IOException) {
            throw CacheException("cache lock operation failed for $directory", cause = error)
        } finally {
            try {
                if (owns(owner.toFile(), token, identity)) {
                    Files.deleteIfExists(owner)
                    Files.deleteIfExists(lock)
                } else if (!ownerWritten && !Files.exists(owner) && lockIdentity(lock.toFile()) == identity) {
                    Files.deleteIfExists(lock)
                }
            } catch (_: IOException) { }
        }
        return true
    }

    private fun processId(): Long {
        val proc = File("/proc/self").canonicalFile.name.toLongOrNull()
        if (proc != null) return proc
        // Desktop JVM fallback; Android and Linux use the native procfs identity above.
        val factory = Class.forName("java.lang.management.ManagementFactory")
        val bean = factory.getMethod("getRuntimeMXBean").invoke(null)
        val type = Class.forName("java.lang.management.RuntimeMXBean")
        return (type.getMethod("getName").invoke(bean) as String).substringBefore('@').toLong()
    }

    private fun lockIdentity(lock: File): Any? = try {
        Files.readAttributes(lock.toPath(), java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS).fileKey()
    } catch (_: IOException) { null }

    private fun owns(owner: File, token: String, identity: Any): Boolean = try {
        lockIdentity(owner.parentFile) == identity && (JsonParser.parse(owner.readText())["token"] as? JsonValue.Text)?.value == token
    } catch (_: Exception) { false }

    private fun heartbeatOwns(owner: File, token: String, identity: Any): Boolean {
        val actual = Files.readAttributes(owner.parentFile.toPath(), java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS).fileKey()
        val value = JsonParser.parse(owner.readText())["token"] as? JsonValue.Text
        return actual == identity && value?.value == token
    }

    private fun staleLock(lock: File): Boolean {
        val started = try {
            val value = JsonParser.parse(File(lock, "owner.json").readText())["started_at"]
            (value as? JsonValue.Text)?.value?.takeIf {
                Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]+)?(Z|[+]00:00)").matches(it)
            }?.let { Instant.parse(it).toEpochMilli() }
        } catch (_: Exception) { null }
        val time = started ?: try { Files.getLastModifiedTime(lock.toPath()).toMillis() } catch (_: IOException) { return false }
        return System.currentTimeMillis() - time >= 120000
    }

    private fun deleteTree(file: File, checkOwnership: () -> Unit = {}) {
        if (!Files.exists(file.toPath(), LinkOption.NOFOLLOW_LINKS)) return
        Files.walk(file.toPath()).use { paths ->
            paths.sorted(Comparator.reverseOrder()).forEach {
                checkOwnership()
                Files.deleteIfExists(it)
            }
        }
    }

    private fun validTree(value: JsonValue, depth: Int): Boolean = when (value) {
        is JsonValue.Object -> depth <= 64 && value.values.values.all { validTree(it, depth + 1) }
        is JsonValue.Array -> depth <= 64 && value.values.all { validTree(it, depth + 1) }
        is JsonValue.Number -> value.value.isFinite()
        else -> true
    }
}
