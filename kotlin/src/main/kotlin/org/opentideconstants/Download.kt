package org.opentideconstants

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest

/** Stage a resolved, checksum-bound release before publishing destination files. */
internal object Download {
    data class Source(val stamp: String, val rows: Map<String, String>, val bytes: ByteArray, val files: Map<String, FileInfo>)

    fun run(cache: Cache, manifest: RemoteBootstrap.Manifest, destination: File, formats: List<Format>,
        overwrite: Boolean, timeout: Double, userAgent: String?, offline: Boolean, proxy: String?, caFile: String?): List<String> {
        val target = manifest.target
        val files = target.files.mapValues { (_, row) -> FileInfo(row.name, row.url.toString(), row.size, row.sha256) }
        return runSource(cache, Source(target.datestamp, manifest.rows, manifest.bytes, files), destination,
            formats, overwrite, timeout, userAgent, offline, proxy, caFile)
    }

    fun runSource(cache: Cache, source: Source, destination: File, formats: List<Format>,
        overwrite: Boolean, timeout: Double, userAgent: String?, offline: Boolean, proxy: String?, caFile: String?): List<String> {
        if (destination.path.isEmpty() || formats.isEmpty() || Format.OTHER in formats) throw InvalidArgumentException("invalid download options")
        val stamp = source.stamp
        val rows = source.rows
        val archive = "OTC_$stamp.jsonl.gz"
        val bgzfNames = listOf(archive, "OTC_$stamp.station-index.json.gz", "OTC_$stamp.index-v1.json.gz", "$archive.gzi")
        val useBgzf = (bgzfNames + "OTC_$stamp.meta.json").all { it in rows }
        val names = mutableListOf<String>()
        for (format in listOf(Format.JSON, Format.JSON_GZ, Format.JSONL)) {
            if (format !in formats) continue
            if (format == Format.JSONL && useBgzf) names.addAll(bgzfNames)
            else names.add("OTC_$stamp.${format.value}")
        }
        names.add("OTC_$stamp.meta.json")
        for (name in names) {
            if (name !in rows) {
                if (name == "OTC_$stamp.json") throw ChecksumException("file not listed", mapOf("file" to name))
                throw ReleaseNotFoundException("file not published", mapOf("file" to name))
            }
        }
        val manifestName = "OTC_$stamp.sha256"
        names.add(manifestName)
        val dir = destination.absoluteFile
        try { Files.createDirectories(dir.toPath()) }
        catch (error: IOException) { throw FileException("cannot create destination", mapOf("path" to dir.path), error) }
        return cache.withReleaseLock(stamp) {
            val todo = mutableListOf<String>()
            val manifestHash = digest(source.bytes)
            for (name in names) {
                val path = File(dir, name)
                val expected = if (name == manifestName) manifestHash else rows.getValue(name)
                if (path.exists()) {
                    if (digest(path) == expected) continue
                    if (!overwrite) throw FileExistsException("file exists with different content", mapOf("path" to path.path))
                }
                todo.add(name)
            }
            val staged = mutableListOf<Pair<File, File>>()
            try {
                val marker = cache.verified(stamp)
                for (name in todo) {
                    val final = File(dir, name)
                    val temporary = try { Files.createTempFile(dir.toPath(), ".tmp-", "").toFile() }
                    catch (error: IOException) { throw FileException("cannot stage download", mapOf("path" to final.path), error) }
                    staged.add(temporary to final)
                    if (name == manifestName) {
                        try { temporary.writeBytes(source.bytes) }
                        catch (error: IOException) { throw FileException("cannot stage checksum", mapOf("path" to temporary.path), error) }
                        continue
                    }
                    val row = source.files[name] ?: throw ChecksumException("file not listed in pointer", mapOf("file" to name))
                    val source = File(cache.releaseDir(stamp), name)
                    val expected = rows.getValue(name)
                    val cachedHash = marker?.get("files")?.get(name)?.get("sha256")?.optionalText()
                    val useCache = cachedHash == expected && source.isFile && digest(source) == expected
                    if (useCache) {
                        try { Files.copy(source.toPath(), temporary.toPath(), StandardCopyOption.REPLACE_EXISTING) }
                        catch (error: IOException) { throw FileException("cannot stage cached file", mapOf("path" to source.path), error) }
                    } else {
                        if (offline) throw OfflineException("file is not cached", mapOf("file" to name))
                        val url = row.url ?: throw ReleaseNotFoundException("file URL unavailable", mapOf("file" to name))
                        Http.download(url, timeout, userAgent, row.size, expected, temporary, proxy, caFile)
                    }
                }
                publish(cache, dir, staged)
                immutableList(staged.map { it.second.path })
            } finally {
                for ((temporary, _) in staged) try { Files.deleteIfExists(temporary.toPath()) } catch (_: IOException) { }
            }
        }
    }

    private fun publish(cache: Cache, directory: File, staged: List<Pair<File, File>>) {
        val backups = mutableListOf<Pair<File, File>>()
        val placed = mutableListOf<File>()
        try {
            for ((_, final) in staged) {
                if (!final.exists()) continue
                val backup = Files.createTempFile(directory.toPath(), ".tmp-bak-", "").toFile()
                try { Files.move(final.toPath(), backup.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE) }
                catch (error: IOException) { Files.deleteIfExists(backup.toPath()); throw error }
                backups.add(backup to final)
            }
            for ((temporary, final) in staged) {
                cache.atomicPublish(temporary, final)
                placed.add(final)
            }
        } catch (error: IOException) {
            val changed = mutableListOf<String>()
            for (path in placed.asReversed()) try { Files.deleteIfExists(path.toPath()) } catch (_: IOException) { changed.add(path.path) }
            for ((backup, final) in backups) try { Files.move(backup.toPath(), final.toPath(), StandardCopyOption.REPLACE_EXISTING) }
                catch (_: IOException) { changed.add(final.path) }
            throw FileException("cannot install download", mapOf("changed" to immutableList(changed)), error)
        } catch (error: CacheException) {
            val changed = mutableListOf<String>()
            for (path in placed.asReversed()) try { Files.deleteIfExists(path.toPath()) } catch (_: IOException) { changed.add(path.path) }
            for ((backup, final) in backups) try { Files.move(backup.toPath(), final.toPath(), StandardCopyOption.REPLACE_EXISTING) }
                catch (_: IOException) { changed.add(final.path) }
            throw FileException("cannot install download", mapOf("changed" to immutableList(changed)), error)
        }
        for ((backup, _) in backups) try { Files.deleteIfExists(backup.toPath()) } catch (_: IOException) { }
    }

    private fun digest(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun digest(file: File): String {
        val hash = MessageDigest.getInstance("SHA-256")
        try {
            file.inputStream().use { input ->
                val buffer = ByteArray(65536)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    hash.update(buffer, 0, count)
                }
            }
        } catch (error: IOException) { throw FileException("cannot read file", mapOf("path" to file.path), error) }
        return hash.digest().joinToString("") { "%02x".format(it) }
    }
}
