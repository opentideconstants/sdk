package org.opentideconstants

import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.io.InputStreamReader
import java.nio.charset.CharacterCodingException
import java.security.MessageDigest
import java.util.zip.GZIPInputStream

/** Recheck exactly the files used by a loaded release without fetching anything. */
internal object Verify {
    fun release(stamp: String, opened: List<File>, cache: Cache?): Boolean {
        val first = opened.firstOrNull() ?: throw ChecksumException("no files to verify")
        val manifest = if (cache == null) File(first.absoluteFile.parentFile, "OTC_$stamp.sha256")
            else File(cache.releaseDir(stamp), "OTC_$stamp.sha256")
        if (!manifest.exists()) throw ChecksumException("checksum file missing", mapOf("file" to first.path))
        if (cache != null) {
            val actual = fileDigest(manifest)
            for (expected in pointerHashes(cache, stamp, manifest.name)) {
                if (!actual.equals(expected, ignoreCase = true)) {
                    throw ChecksumException("checksum file differs from cached pointer", mapOf("file" to manifest.path, "expected" to expected, "actual" to actual))
                }
            }
        }
        val rows = manifestRows(manifest)
        for (file in opened) if (!file.isFile) throw FileException("cannot read ${file.path}", mapOf("path" to file.path))
        for (file in opened) {
            val expected = rows[file.name] ?: throw ChecksumException("not listed", mapOf("file" to file.path))
            val actual = fileDigest(file)
            if (actual != expected) throw ChecksumException("checksum mismatch", mapOf("file" to file.path, "expected" to expected, "actual" to actual))
        }
        for (file in opened.filter { it.name == "OTC_$stamp.json.gz" }) {
            val json = File(file.parentFile, file.name.removeSuffix(".gz"))
            val expected = rows[json.name] ?: throw ChecksumException("not listed", mapOf("file" to json.path))
            val input = try { FileInputStream(file) } catch (error: IOException) { throw FileException("cannot read ${file.path}", mapOf("path" to file.path), error) }
            val actual = try { input.use { gzip -> GZIPInputStream(gzip).use { digest(it) } } }
                catch (error: IOException) { throw InvalidReleaseException("invalid gzip", cause = error) }
            if (actual != expected) throw ChecksumException("checksum mismatch", mapOf("file" to json.path, "expected" to expected, "actual" to actual))
        }
        return true
    }

    private fun fileDigest(file: File): String = try {
        file.inputStream().use { digest(it) }
    } catch (error: IOException) { throw FileException("cannot read ${file.path}", mapOf("path" to file.path), error) }

    private fun digest(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(65536)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun manifestRows(file: File): Map<String, String> {
        val rows = linkedMapOf<String, String>()
        try {
            InputStreamReader(file.inputStream(), Charsets.UTF_8.newDecoder()).buffered().use { reader ->
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isBlank()) continue
                    val parts = line.split(Regex("[ \\t]+"), limit = 2)
                    if (parts.size != 2) throw InvalidReleaseException("invalid checksum row")
                    val sha = parts[0]
                    val name = parts[1].trim().trim('*')
                    val evidence = Regex("evidence/sha256/[0-9a-f]{64}\\.json").matches(name)
                    if (!Regex("[a-fA-F0-9]{64}").matches(sha) || name.isEmpty() || name == "." || name == ".." ||
                        '\\' in name || '\u0000' in name || Regex("^[A-Za-z]:").containsMatchIn(name) || ('/' in name && !evidence) || name in rows) {
                        throw InvalidReleaseException("invalid/duplicate checksum row")
                    }
                    rows[name] = sha.lowercase()
                }
            }
        } catch (error: CharacterCodingException) {
            throw InvalidReleaseException("checksum file not UTF8", cause = error)
        } catch (error: IOException) {
            throw FileException("cannot read ${file.path}", mapOf("path" to file.path), error)
        }
        if (rows.isEmpty()) throw InvalidReleaseException("no valid checksum rows")
        return rows
    }

    private fun readPointer(file: File): ByteArray? {
        val limit = 16 * 1024 * 1024
        return file.inputStream().use { input ->
            val output = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(65536)
            var total = 0
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > limit) return null
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
    }

    private fun pointerHashes(cache: Cache, stamp: String, manifestName: String): List<String> {
        val hashes = mutableListOf<String>()
        for (name in listOf("OTC_latest-f1.json", "OTC_latest.json")) {
            val pointer = File(cache.base, "pointer/$name")
            try {
                // Pointer downloads are already capped by the shared HTTP bootstrap limit.
                if (!pointer.isFile || pointer.length() > 16L * 1024 * 1024) continue
                val bytes = readPointer(pointer) ?: continue
                val text = Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
                val document = JsonParser.parse(text)
                if ((document["datestamp"] as? JsonValue.Text)?.value != stamp) continue
                val files = (document["files"] as? JsonValue.Array)?.values ?: continue
                for (entry in files) {
                    if ((entry["name"] as? JsonValue.Text)?.value == manifestName) {
                        (entry["sha256"] as? JsonValue.Text)?.value?.let { hashes.add(it) }
                    }
                }
            } catch (_: IOException) { } catch (_: IllegalArgumentException) { }
        }
        return hashes
    }
}
