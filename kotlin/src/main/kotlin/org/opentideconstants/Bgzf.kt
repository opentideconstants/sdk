package org.opentideconstants

import java.io.ByteArrayInputStream
import java.io.DataInput
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.RandomAccessFile
import java.io.Reader
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.DigestInputStream
import java.util.zip.CRC32
import java.util.zip.DataFormatException
import java.util.zip.GZIPInputStream
import java.util.zip.Inflater

/** Authenticated BGZF station spans. Release metadata validation belongs to the caller. */
internal class Bgzf private constructor(private val archive: File, private val remote: Remote?) : StationSource {
    private data class Remote(val url: String, val timeout: Double, val userAgent: String?, val proxy: String?, val caFile: String?)
    constructor(archive: File) : this(archive, null)
    constructor(archive: File, url: String, timeout: Double, userAgent: String?, proxy: String? = null, caFile: String? = null) : this(archive, Remote(url, timeout, userAgent, proxy, caFile))
    private data class Block(val physical: Long, val logical: Long)
    private data class Row(val offset: Long, val length: Int, val sha256: String, val physical: Long,
        val compressedLength: Long, val blockCount: Int, val skip: Int)

    val metadata: JsonValue.Object
    val entries: List<IndexEntry>
    private val rows: Map<String, Row>
    private val handle: RandomAccessFile?
    private val archiveSize: Long
    private var closed = false

    init {
        val name = archive.name
        requireArgument(Regex("OTC_[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?\\.jsonl\\.gz").matches(name), "invalid BGZF filename")
        val stem = name.removeSuffix(".jsonl.gz")
        val stamp = stem.removePrefix("OTC_")
        val directory = archive.absoluteFile.parentFile
        val manifest = manifest(File(directory, "$stem.sha256"))
        val archiveName = "$stem.jsonl.gz"
        val gziName = "$archiveName.gzi"
        val stationName = "$stem.station-index.json.gz"
        val indexName = "$stem.index-v1.json.gz"
        val metaName = "$stem.meta.json"
        val archiveHash = requiredHash(manifest, archiveName)
        val gziHash = requiredHash(manifest, gziName)
        val stationBytes = checked(File(directory, stationName), requiredHash(manifest, stationName))
        val indexBytes = checked(File(directory, indexName), requiredHash(manifest, indexName))
        val metaBytes = checked(File(directory, metaName), requiredHash(manifest, metaName))
        val gziBytes = checked(File(directory, gziName), gziHash)
        val stationDirectory = Index.parse(gunzip(stationBytes))
        val discovery = discovery(indexBytes)
        metadata = Index.parse(metaBytes)
        val bgzf = stationDirectory["bgzf"].objectValue()
        val provenance = stationDirectory["provenance"].objectValue()
        val logicalName = "$stem.jsonl"
        val logicalSize = integer(stationDirectory["jsonl_size"])
        val physicalSize = integer(bgzf["bytes"])
        demand(integer(stationDirectory["index_version"]) == 1L && stationDirectory["datestamp"].optionalText() == stamp &&
            stationDirectory["jsonl"].optionalText() == logicalName && logicalSize > 0 && physicalSize > 0 &&
            digestPattern.matches(stationDirectory["jsonl_sha256"].requiredText()) &&
            bgzf["filename"].optionalText() == archiveName && bgzf["sha256"].optionalText() == archiveHash &&
            bgzf["gzi_filename"].optionalText() == gziName && bgzf["gzi_sha256"].optionalText() == gziHash &&
            provenance["metadata_sha256"].optionalText() == requiredHash(manifest, metaName) &&
            provenance["existing_index_sha256"].optionalText() == discovery.sha256 &&
            metadata["release"]["datestamp"].optionalText() == stamp)
        if (remote == null) demand(Index.io(archive) { archive.length() } == physicalSize)
        archiveSize = physicalSize
        for (key in listOf("index_version", "datestamp", "jsonl", "jsonl_sha256", "jsonl_size")) {
            demand(indexValueMatches(discovery.fields[key] ?: JsonValue.Null, stationDirectory[key]))
        }
        if ("by" in discovery.fields) demand(discovery.fields["by"] is JsonValue.Text)
        if ("discovery_index_version" in discovery.fields) demand(integer(discovery.fields.getValue("discovery_index_version")) == 1L)
        val starts = blocks(gziBytes, physicalSize, logicalSize)
        entries = immutableList(discovery.entries)
        val indexed = entries.associate { it.id to (it.offset to it.length) }
        var previousEnd = -1L
        for ((_, span) in indexed) {
            val (offset, length) = span
            demand(offset > previousEnd && offset < logicalSize && length.toLong() <= logicalSize - offset)
            previousEnd = offset + length
        }
        val result = linkedMapOf<String, Row>()
        for (value in stationDirectory["stations"].arrayValue()) {
            val entry = value.objectValue()
            val id = entry["station_id"].requiredText()
            val offset = integer(entry["offset"])
            val recordLength = length(entry["length"])
            val physical = integer(entry["compressed_offset"])
            val compressedLength = integer(entry["compressed_length"])
            val blockCount = length(entry["block_count"])
            val sha = entry["sha256"].requiredText()
            val virtualText = entry["bgzf_virtual_offset"].requiredText()
            val virtual = virtualText.toULongOrNull()
            demand(indexed[id] == (offset to recordLength) && id !in result && digestPattern.matches(sha) &&
                virtual != null && Regex("0|[1-9][0-9]*").matches(virtualText) && physical >= 0 && compressedLength > 0 &&
                physical < physicalSize && compressedLength <= physicalSize - physical)
            var first = 0
            var upper = starts.size
            while (first + 1 < upper) {
                val middle = (first + upper) ushr 1
                if (starts[middle].logical <= offset) first = middle else upper = middle
            }
            demand(blockCount <= starts.size - first)
            val skip = offset - starts[first].logical
            val last = first + blockCount
            val end = if (last < starts.size) starts[last].physical else physical + compressedLength
            demand(starts[first].physical == physical && skip in 0..65535 &&
                virtual!! shr 16 == physical.toULong() && virtual and 65535uL == skip.toULong() &&
                end == physical + compressedLength && (last == starts.size || offset + recordLength <= starts[last].logical) &&
                offset + recordLength > starts[last - 1].logical)
            result[id] = Row(offset, recordLength, sha, physical, compressedLength, blockCount, skip.toInt())
        }
        demand(result.isNotEmpty() && result.size == indexed.size)
        rows = immutableMap(result)
        handle = if (remote == null) Index.io(archive) { RandomAccessFile(archive, "r") } else null
    }

    fun recordInfo(id: String): Pair<String, Int>? = rows[id]?.let { it.sha256 to it.length }

    override fun read(id: String): JsonValue {
        val record = readBytes(id) ?: return JsonValue.Null
        val station = Index.parse(record, streamFull = true)
        demand(station["station_id"].optionalText() == id)
        return station
    }

    @Synchronized
    fun readBytes(id: String): ByteArray? {
        if (closed) throw FileException("release is closed")
        val row = rows[id] ?: return null
        return Index.io(archive) {
            val input: DataInput = if (remote == null) handle!!.apply { seek(row.physical) } else remoteSpan(remote, row)
            decode(row, input)
        }
    }

    /** Reads a record of a remote archive without holding this source's lock, so that several can be read at once. */
    fun fetchRemote(id: String): ByteArray? {
        if (closed) throw FileException("release is closed")
        val source = remote ?: return null
        val row = rows[id] ?: return null
        return Index.io(archive) { decode(row, remoteSpan(source, row)) }
    }

    private fun remoteSpan(source: Remote, row: Row): DataInput {
        if (row.compressedLength > Int.MAX_VALUE) throw NetworkException("BGZF range too large")
        return DataInputStream(ByteArrayInputStream(Http.range(source.url, row.physical, row.compressedLength.toInt(),
            archiveSize, source.timeout, source.userAgent, source.proxy, source.caFile)))
    }

    private fun decode(row: Row, input: DataInput): ByteArray {
        val record = ByteArray(row.length)
        var physical = 0L
        var written = 0
        var skip = row.skip
        var members = 0
        while (physical < row.compressedLength) {
            val prefix = ByteArray(12)
            input.readFully(prefix)
            demandChecksum(prefix[0] == 31.toByte() && prefix[1] == 139.toByte() && prefix[2] == 8.toByte() && prefix[3] == 4.toByte())
            val extraLength = u16(prefix, 10)
            demandChecksum(extraLength >= 6 && 12L + extraLength + 8 <= row.compressedLength - physical)
            val extra = ByteArray(extraLength)
            input.readFully(extra)
            var cursor = 0
            var memberSize = 0
            while (cursor < extra.size) {
                demandChecksum(cursor + 4 <= extra.size)
                val count = u16(extra, cursor + 2)
                demandChecksum(cursor + 4 + count <= extra.size)
                if (extra[cursor] == 66.toByte() && extra[cursor + 1] == 67.toByte()) {
                    demandChecksum(count == 2 && memberSize == 0)
                    memberSize = u16(extra, cursor + 4) + 1
                }
                cursor += 4 + count
            }
            demandChecksum(memberSize >= 12 + extraLength + 8 && memberSize <= 65536 && memberSize.toLong() <= row.compressedLength - physical)
            val member = ByteArray(memberSize)
            prefix.copyInto(member)
            extra.copyInto(member, 12)
            input.readFully(member, 12 + extraLength, memberSize - 12 - extraLength)
            val decoded = gunzipBlock(member, 12 + extraLength)
            if (members == 0) demandChecksum(skip < decoded.size)
            val count = minOf(decoded.size - skip, record.size - written)
            if (count > 0) decoded.copyInto(record, written, skip, skip + count)
            written += count
            skip = 0
            physical += memberSize
            members++
        }
        demandChecksum(physical == row.compressedLength && members == row.blockCount && written == record.size && digest(record) == row.sha256)
        return record
    }

    @Synchronized
    override fun close() {
        if (!closed) {
            closed = true
            if (handle != null) Index.io(archive) { handle.close() }
        }
    }

    private companion object {
        data class Discovery(val fields: Map<String, JsonValue>, val entries: List<IndexEntry>, val sha256: String)
        val digestPattern = Regex("[0-9a-f]{64}")
        fun demand(value: Boolean) { if (!value) throw InvalidReleaseException("invalid BGZF directory or index") }
        fun demandChecksum(value: Boolean) { if (!value) throw ChecksumException("invalid BGZF station record") }
        fun requireArgument(value: Boolean, message: String) { if (!value) throw InvalidArgumentException(message) }
        fun integer(value: JsonValue): Long = (value as? JsonValue.Integer)?.value ?: throw InvalidReleaseException("expected BGZF integer")
        fun length(value: JsonValue): Int {
            val n = integer(value)
            demand(n in 1..Int.MAX_VALUE.toLong())
            return n.toInt()
        }
        fun u16(bytes: ByteArray, offset: Int): Int = (bytes[offset].toInt() and 255) or ((bytes[offset + 1].toInt() and 255) shl 8)
        fun digest(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        fun manifest(file: File): Map<String, String> {
            val text = Index.io(file) { file.readText(Charsets.UTF_8) }
            val rows = linkedMapOf<String, String>()
            for (line in text.lines().filter { it.isNotBlank() }) {
                val match = Regex("([a-fA-F0-9]{64})[ \\t]+\\*?(.+)").matchEntire(line)
                    ?: throw InvalidReleaseException("invalid BGZF checksum row")
                val name = match.groupValues[2].trim().trim('*')
                val evidence = Regex("evidence/sha256/[0-9a-f]{64}\\.json").matches(name)
                demand(name.isNotEmpty() && name != "." && name != ".." && '\\' !in name && '\u0000' !in name &&
                    !Regex("^[A-Za-z]:").containsMatchIn(name) && ('/' !in name || evidence))
                demand(rows.put(name, match.groupValues[1].lowercase()) == null)
            }
            return rows
        }
        fun requiredHash(rows: Map<String, String>, name: String): String = rows[name] ?: throw ChecksumException("not listed", mapOf("file" to name))
        fun checked(file: File, expected: String): ByteArray {
            val bytes = Index.io(file) { file.readBytes() }
            if (digest(bytes) != expected) throw ChecksumException("checksum mismatch", mapOf("file" to file.path))
            return bytes
        }
        fun gunzip(bytes: ByteArray): ByteArray = try {
            GZIPInputStream(ByteArrayInputStream(bytes)).use { it.readBytes() }
        } catch (error: IOException) {
            throw InvalidReleaseException("invalid BGZF bootstrap gzip", cause = error)
        }
        fun discovery(bytes: ByteArray): Discovery = try {
            val hash = MessageDigest.getInstance("SHA-256")
            DigestInputStream(GZIPInputStream(ByteArrayInputStream(bytes)), hash).use { input ->
                val cursor = DiscoveryCursor(InputStreamReader(input, Charsets.UTF_8.newDecoder()).buffered())
                val (fields, entries) = cursor.read()
                Discovery(fields, entries, hash.digest().joinToString("") { "%02x".format(it) })
            }
        } catch (error: IOException) {
            throw InvalidReleaseException("invalid BGZF discovery gzip or UTF8", cause = error)
        } catch (error: IllegalArgumentException) {
            throw InvalidReleaseException("invalid BGZF discovery JSON", cause = error)
        }
        fun gunzipBlock(bytes: ByteArray, headerLength: Int): ByteArray {
            val inflater = Inflater(true)
            try {
                inflater.setInput(bytes, headerLength, bytes.size - headerLength - 8)
                val buffer = ByteArray(65537)
                var used = 0
                while (!inflater.finished() && used < buffer.size) {
                    val count = inflater.inflate(buffer, used, buffer.size - used)
                    demandChecksum(count > 0 || inflater.finished())
                    used += count
                }
                demandChecksum(inflater.finished() && inflater.remaining == 0 && used <= 65536)
                val trailer = ByteBuffer.wrap(bytes, bytes.size - 8, 8).order(ByteOrder.LITTLE_ENDIAN)
                val expectedCrc = trailer.int.toLong() and 0xffffffffL
                val expectedSize = trailer.int.toLong() and 0xffffffffL
                val crc = CRC32().apply { update(buffer, 0, used) }.value
                demandChecksum(expectedSize == used.toLong() && expectedCrc == crc)
                return buffer.copyOf(used)
            } catch (error: DataFormatException) {
                throw ChecksumException("invalid BGZF member", cause = error)
            } finally {
                inflater.end()
            }
        }
        fun blocks(bytes: ByteArray, physicalSize: Long, logicalSize: Long): List<Block> {
            demand(bytes.size >= 8 && (bytes.size - 8) % 16 == 0)
            val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            demand(buffer.long == (bytes.size - 8L) / 16L)
            val result = mutableListOf(Block(0, 0))
            while (buffer.hasRemaining()) {
                val physical = buffer.long
                val logical = buffer.long
                val last = result.last()
                demand(physical > last.physical && logical > last.logical && physical < physicalSize && logical < logicalSize && logical - last.logical <= 65536)
                result.add(Block(physical, logical))
            }
            return result
        }
    }

    /** Frames one discovery entry at a time; JsonParser validates each complete JSON value. */
    private class DiscoveryCursor(private val input: Reader) {
        // The characters come a buffer at a time, not one Reader.read() call per character.
        private val buffer = CharArray(65536)
        private var position = 0
        private var limit = 0
        private fun peek(): Int {
            if (position == limit) {
                position = 0
                limit = maxOf(0, input.read(buffer, 0, buffer.size))
                if (limit == 0) return -1
            }
            return buffer[position].code
        }
        private fun readChar(): Int = peek().also { if (it >= 0) position++ }
        private fun isWhitespace(character: Int) = character == 9 || character == 10 || character == 13 || character == 32
        private fun whitespace() { while (isWhitespace(peek())) readChar() }
        private fun take(character: Char): Boolean {
            if (peek() != character.code) return false
            readChar()
            return true
        }
        private fun expect(character: Char) { require(take(character)) { "expected $character" } }

        fun read(): Pair<Map<String, JsonValue>, List<IndexEntry>> {
            val fields = linkedMapOf<String, JsonValue>()
            var entries: List<IndexEntry>? = null
            whitespace()
            expect('{')
            whitespace()
            if (!take('}')) while (true) {
                whitespace()
                val key = JsonParser.parse(rawValue()).requiredText()
                whitespace()
                expect(':')
                whitespace()
                if (key == "stations") entries = stations() else fields[key] = JsonParser.parse(rawValue())
                whitespace()
                if (take('}')) break
                expect(',')
            }
            whitespace()
            require(peek() == -1) { "trailing discovery JSON" }
            return fields to requireNotNull(entries) { "missing discovery stations" }
        }

        private fun stations(): List<IndexEntry> {
            expect('[')
            whitespace()
            val result = mutableListOf<IndexEntry>()
            if (!take(']')) while (true) {
                val entry = JsonParser.parse(rawValue()).objectValue()
                result.add(IndexEntry(entry, integer(entry["offset"]), length(entry["length"])))
                whitespace()
                if (take(']')) break
                expect(',')
                whitespace()
            }
            return result
        }

        private fun rawValue(): String {
            whitespace()
            require(peek() >= 0) { "missing JSON value" }
            val result = StringBuilder()
            var depth = 0
            var quoted = false
            var escaped = false
            val first = peek()
            val compound = first == '{'.code || first == '['.code
            val string = first == '"'.code
            while (true) {
                val current = peek()
                require(current >= 0) { "incomplete JSON value" }
                if (!quoted && !compound && !string && (current == ','.code || current == ']'.code || current == '}'.code || isWhitespace(current))) break
                val character = readChar().toChar()
                result.append(character)
                if (quoted) {
                    if (escaped) escaped = false else if (character == '\\') escaped = true else if (character == '"') quoted = false
                } else {
                    when (character) {
                        '"' -> quoted = true
                        '{', '[' -> depth++
                        '}', ']' -> depth--
                    }
                }
                if ((compound && depth == 0 && !quoted) || (string && result.length > 1 && !quoted)) break
            }
            return result.toString()
        }
    }
}
