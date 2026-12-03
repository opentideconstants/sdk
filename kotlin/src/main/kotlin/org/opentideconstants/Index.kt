package org.opentideconstants

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.math.BigDecimal
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest

internal class IndexEntry(val summary: JsonValue.Object, val offset: Long, val length: Int) {
    val id: String get() = summary["station_id"].requiredText()
    val status: String get() = summary["status"].requiredText()
    val sets: List<JsonValue> get() = summary["sets"].arrayValue()
}

// The reader supplies semantic validation after metadata/header validation.
// The index owns byte spans and summaries, never a whole release's station bodies.
internal object Index {
    private const val MAX_INTEGER = 9007199254740991L
    private val strings = listOf("station_id", "status", "name", "name_folded", "country", "type", "kind", "reference_station_id", "offsets_licence_id", "recommended_set_id")
    private val setStrings = listOf("set_id", "source", "source_type", "quantity", "qc_status", "convention_id", "licence_id")
    private val currentKeys = listOf("bin", "reference_bin", "reference_station_id", "licence_id")
    private val adjustments = listOf("time_adj_max_flood_min", "time_adj_max_ebb_min", "time_adj_slack_before_flood_min", "time_adj_slack_before_ebb_min", "flood_amp_ratio", "ebb_amp_ratio")
    private val privateKeys = listOf("source_record_id", "source_version", "datum")

    fun prepare(
        file: File,
        foldName: (String) -> String,
        validateStation: (JsonValue.Object) -> Unit,
        validateEntries: (List<IndexEntry>) -> Unit,
        indexPath: File? = null,
        expectedSha256: String? = null,
        expectedSize: Long? = null,
        logger: ((String) -> Unit)? = null,
        projectSourceForValidation: Boolean = false
    ): StationIndex {
        if (!Regex("OTC_[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?\\.jsonl").matches(file.name)) {
            throw InvalidArgumentException("index requires a local JSONL filename")
        }
        val stamp = file.name.removePrefix("OTC_").removeSuffix(".jsonl")
        val digest = MessageDigest.getInstance("SHA-256")
        var size = 0L
        io(file) {
            file.inputStream().use { input ->
                val buffer = ByteArray(65536)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                    size += count
                }
            }
        }
        val hash = digest.digest().joinToString("") { "%02x".format(it) }
        if ((expectedSha256 != null && hash != expectedSha256.lowercase()) || (expectedSize != null && size != expectedSize)) {
            invalidate(indexPath, logger)
            throw ChecksumException("checksum mismatch", mapOf("file" to file.path, "expected" to expectedSha256, "actual" to hash))
        }
        if (indexPath?.isFile == true) {
            try {
                val document = parse(io(indexPath) { indexPath.readBytes() })
                val entries = authenticate(document, file, stamp, hash, size, foldName)
                validateEntries(entries)
                return StationIndex(document, entries, false, file, indexPath, foldName, validateStation, logger)
            } catch (_: InvalidReleaseException) {
                invalidate(indexPath, logger)
            } catch (_: FileException) {
                invalidate(indexPath, logger)
            }
        }
        val entries = mutableListOf<IndexEntry>()
        eachLine(file) { bytes, length, offset ->
            val row = parse(bytes, forIndex = projectSourceForValidation, length = length)
            validateStation(row)
            entries.add(IndexEntry(project(row, offset, length, foldName), offset, length))
        }
        val resolved = resolveKinds(entries)
        validateRows(resolved, foldName)
        validateEntries(resolved)
        val document = JsonValue.Object(linkedMapOf(
            "index_version" to JsonValue.Integer(1), "discovery_index_version" to JsonValue.Integer(1),
            "datestamp" to JsonValue.Text(stamp), "jsonl" to JsonValue.Text(file.name),
            "jsonl_sha256" to JsonValue.Text(hash), "jsonl_size" to JsonValue.Integer(size),
            "by" to JsonValue.Text("opentideconstants-kotlin/0.1.2"),
            "stations" to JsonValue.Array(resolved.map { it.summary })
        ))
        if (indexPath != null) {
            try {
                writeIndex(indexPath, CacheJson.encode(document))
            } catch (_: IOException) {
                logger?.invoke("opentideconstants: cannot cache index-v1.json")
            }
        }
        return StationIndex(document, resolved, true, file, indexPath, foldName, validateStation, logger)
    }

    private fun authenticate(document: JsonValue.Object, file: File, stamp: String, hash: String, size: Long, fold: (String) -> String): List<IndexEntry> {
        demand(integer(document["index_version"]) == 1L && document["datestamp"].optionalText() == stamp &&
            document["jsonl"].optionalText() == file.name && document["jsonl_sha256"].optionalText() == hash &&
            integer(document["jsonl_size"]) == size && document["by"] is JsonValue.Text)
        if ("discovery_index_version" in document.values) demand(integer(document["discovery_index_version"]) == 1L)
        val entries = document["stations"].arrayValue().map {
            val row = it.objectValue()
            val offset = integer(row["offset"])
            val length = integer(row["length"])
            demand(offset != null && length != null && offset in 0..MAX_INTEGER && length in 1..Int.MAX_VALUE.toLong() && offset <= size && length <= size - offset)
            IndexEntry(row, offset!!, length!!.toInt())
        }
        validateRows(entries, fold)
        val resolved = resolveKinds(entries)
        entries.zip(resolved).forEach { (entry, actual) -> demand(indexValueMatches(entry.summary["kind"], actual.summary["kind"])) }
        io(file) {
            RandomAccessFile(file, "r").use { handle ->
                var end = 0L
                for (entry in entries.sortedWith(Comparator { left, right -> left.offset.compareTo(right.offset) })) {
                    demand(entry.offset >= end)
                    whitespace(handle, end, entry.offset)
                    if (entry.status != "active") {
                        handle.seek(entry.offset)
                        val bytes = ByteArray(entry.length)
                        handle.readFully(bytes)
                        val row = parse(bytes)
                        demand(row["station_id"].optionalText() == entry.id && (row["status"].optionalText() ?: "active") == entry.status)
                    }
                    end = entry.offset + entry.length
                }
                whitespace(handle, end, size)
            }
        }
        return immutableList(entries)
    }

    internal fun validateRows(entries: List<IndexEntry>, fold: (String) -> String) {
        demand(entries.map { it.id }.distinct().size == entries.size)
        val allSets = entries.flatMap { it.sets }.map { it.objectValue() }
        val privateCounts = allSets.map { set -> privateKeys.count { it in set.values } }
        demand(privateCounts.all { it == 0 } || privateCounts.all { it == 3 })
        val binsPresent = allSets.any { "current_bins" in it.values }
        demand(!binsPresent || allSets.all { "current_bins" in it.values })
        val offsetsPresent = entries.any { "subordinate_offsets" in it.summary.values }
        var fullOffsets: Boolean? = null
        for (entry in entries) {
            val row = entry.summary
            for (key in strings + listOf("lat", "lon", "aliases", "sets", "offset", "length")) demand(key in row.values)
            strings.forEach { row[it].optionalText() }
            row["lat"].optionalNumber()
            row["lon"].optionalNumber()
            demand(indexValueMatches(row["name_folded"], row["name"].optionalText()?.let { JsonValue.Text(fold(it)) } ?: JsonValue.Null))
            if (entry.status == "active") {
                demand(row["lat"].optionalNumber()?.let { it in -90.0..90.0 } == true && row["lon"].optionalNumber()?.let { it in -180.0..180.0 } == true)
            }
            row["aliases"].objectValue().values.values.forEach { aliases -> aliases.arrayValue().forEach { it.requiredText() } }
            if ("subordinate_offsets" in row.values) {
                if (row["subordinate_offsets"] !== JsonValue.Null) row["subordinate_offsets"].objectValue()
                demand(indexValueMatches(row["reference_station_id"], row["subordinate_offsets"]["reference_station_id"]) &&
                    indexValueMatches(row["offsets_licence_id"], row["subordinate_offsets"]["licence_id"]))
            } else if (offsetsPresent) demand(row["reference_station_id"] === JsonValue.Null && row["offsets_licence_id"] === JsonValue.Null)
            for (value in entry.sets) {
                val set = value.objectValue()
                (setStrings + "constituents").forEach { demand(it in set.values) }
                setStrings.forEach { set[it].optionalText() }
                val names = set["constituents"].arrayValue().map { it.requiredText() }
                demand(names.distinct().size == names.size)
                if ("current_bins" in set.values) set["current_bins"].arrayValue().forEach { demand(integer(it)?.let { n -> n in 1..MAX_INTEGER } == true) }
                for (key in listOf("fallback", "datum")) if (set[key] !== JsonValue.Null) set[key].objectValue()
                for (key in listOf("source_record_id", "source_version")) set[key].optionalText()
            }
            if ("current_offsets" in row.values) {
                for (value in row["current_offsets"].arrayValue()) {
                    val offset = value.objectValue()
                    currentKeys.forEach { demand(it in offset.values) }
                    for (key in listOf("bin", "reference_bin")) demand(integer(offset[key])?.let { it in 1..MAX_INTEGER } == true)
                    offset["reference_station_id"].optionalText()
                    offset["licence_id"].optionalText()
                    val count = adjustments.count { it in offset.values }
                    demand(count == 0 || count == adjustments.size)
                    demand(fullOffsets == null || fullOffsets == (count == adjustments.size))
                    fullOffsets = count == adjustments.size
                    if (fullOffsets) adjustments.forEach { offset[it].optionalNumber() }
                }
            }
            if ("subordinate_offset_alternatives" in row.values) {
                row["subordinate_offset_alternatives"].arrayValue().forEach { it.objectValue() }
            }
            if ("prediction_profiles" in row.values) row["prediction_profiles"].objectValue()
        }
    }

    internal fun project(row: JsonValue.Object, offset: Long, length: Int, fold: (String) -> String): JsonValue.Object {
        fun text(value: JsonValue): JsonValue = if (value is JsonValue.Text) value else JsonValue.Null
        val sets = row["constant_sets"].optionalArray().map { raw ->
            val values = setStrings.associateWith { text(raw[it]) }.toMutableMap()
            values["constituents"] = JsonValue.Array(raw["constituents"].optionalArray().map { it["name"] }.filterIsInstance<JsonValue.Text>())
            values["fallback"] = raw["fallback"]
            values["current_bins"] = JsonValue.Array(raw["current_bins"].optionalArray().map { it["bin"] })
            JsonValue.Object(values)
        }
        val aliases = if (row["aliases"] === JsonValue.Null) emptyMap() else row["aliases"].objectValue().values.mapValues { (_, value) ->
            JsonValue.Array(when (value) {
                is JsonValue.Text -> listOf(value)
                is JsonValue.Array -> value.values.filterIsInstance<JsonValue.Text>()
                else -> emptyList()
            })
        }
        val values = linkedMapOf<String, JsonValue>(
            "offset" to JsonValue.Integer(offset), "length" to JsonValue.Integer(length.toLong()),
            "station_id" to row["station_id"], "status" to (row["status"].nullable() ?: JsonValue.Text("active")),
            "name" to text(row["name"]), "name_folded" to ((row["name"] as? JsonValue.Text)?.let { JsonValue.Text(fold(it.value)) } ?: JsonValue.Null),
            "country" to text(row["country"]), "type" to text(row["type"]),
            "lat" to (row["lat"].takeIf { it is JsonValue.Integer || it is JsonValue.Number } ?: JsonValue.Null),
            "lon" to (row["lon"].takeIf { it is JsonValue.Integer || it is JsonValue.Number } ?: JsonValue.Null),
            "kind" to JsonValue.Null, "aliases" to JsonValue.Object(aliases),
            "reference_station_id" to text(row["subordinate_offsets"]["reference_station_id"]),
            "offsets_licence_id" to text(row["subordinate_offsets"]["licence_id"]),
            "recommended_set_id" to text(row["recommended_set_id"]), "sets" to JsonValue.Array(sets),
            "subordinate_offsets" to row["subordinate_offsets"],
            "current_offsets" to JsonValue.Array(row["current_offsets"].optionalArray().map { current -> JsonValue.Object(currentKeys.associateWith { current[it] }) })
        )
        for (key in listOf("subordinate_offset_alternatives", "prediction_profiles")) if (key in row.values) values[key] = row[key]
        values["kind"] = ownKind(JsonValue.Object(values))
        return JsonValue.Object(values)
    }

    private fun ownKind(row: JsonValue.Object): JsonValue {
        val id = row["recommended_set_id"].optionalText() ?: return JsonValue.Null
        val set = row["sets"].arrayValue().firstOrNull { it["set_id"].optionalText() == id } ?: return JsonValue.Null
        return JsonValue.Text(when (set["quantity"].optionalText()) { "water_level" -> "tide"; "current" -> "current"; else -> "other" })
    }

    internal fun resolveKinds(entries: List<IndexEntry>): List<IndexEntry> {
        val active = entries.filter { it.status == "active" }.associateBy { it.id }
        return immutableList(entries.map { entry ->
            var current = entry
            var kind = ownKind(current.summary)
            val seen = mutableSetOf(entry.id)
            for (depth in 0 until 16) {
                if (kind !== JsonValue.Null || current.summary["type"].optionalText() != "subordinate") break
                val id = current.summary["reference_station_id"].optionalText() ?: break
                if (!seen.add(id)) break
                current = active[id] ?: break
                kind = ownKind(current.summary)
            }
            IndexEntry(JsonValue.Object(entry.summary.values + ("kind" to kind)), entry.offset, entry.length)
        })
    }

    internal fun compare(entry: IndexEntry, row: JsonValue.Object, entries: List<IndexEntry>, fold: (String) -> String,
        byId: Map<String, IndexEntry>? = null) {
        var actual = project(row, entry.offset, entry.length, fold)
        if (actual["kind"] === JsonValue.Null && actual["type"].optionalText() == "subordinate") {
            // Station ids are unique, so the entry the map names is the one a scan of entries finds.
            val referenceId = actual["reference_station_id"].optionalText()
            val reference = if (byId != null) referenceId?.let { byId[it] }?.takeIf { it.status == "active" }
                else entries.firstOrNull { it.status == "active" && it.id == referenceId }
            actual = JsonValue.Object(actual.values + ("kind" to (reference?.summary?.get("kind") ?: JsonValue.Null)))
        }
        (strings + listOf("lat", "lon", "aliases")).forEach { demand(indexValueMatches(entry.summary[it], actual[it])) }
        val sourceSets = row["constant_sets"].optionalArray()
        val projected = actual["sets"].arrayValue()
        demand(entry.sets.size == projected.size)
        val hasFallback = entries.any { candidate -> candidate.sets.any { "fallback" in it.objectValue().values } }
        for (i in entry.sets.indices) {
            val set = entry.sets[i].objectValue()
            (setStrings + "constituents").forEach { demand(indexValueMatches(set[it], projected[i][it])) }
            for (key in listOf("fallback", "current_bins")) {
                if (key in set.values) demand(indexValueMatches(set[key], projected[i][key]))
                else if (key == "fallback" && hasFallback) demand(projected[i][key] === JsonValue.Null)
            }
            for (key in privateKeys) if (key in set.values) demand(indexValueMatches(set[key], sourceSets[i][key]))
        }
        for (key in listOf("subordinate_offsets", "subordinate_offset_alternatives", "prediction_profiles")) {
            if (key in entry.summary.values) demand(indexValueMatches(entry.summary[key], row[key]))
            else if (key == "subordinate_offsets" && entries.any { key in it.summary.values }) demand(row[key] === JsonValue.Null)
        }
        if ("current_offsets" in entry.summary.values) {
            val indexed = entry.summary["current_offsets"].arrayValue()
            val source = row["current_offsets"].optionalArray()
            demand(indexed.size == source.size)
            for (i in indexed.indices) {
                for ((key, value) in indexed[i].objectValue().values) demand(indexValueMatches(value, source[i][key]))
            }
        } else demand(row["current_offsets"].optionalArray().isEmpty())
    }

    internal fun parse(bytes: ByteArray, forIndex: Boolean = false, length: Int = bytes.size, streamFull: Boolean = false): JsonValue.Object = try {
        if (forIndex || streamFull) IndexJsonParser.parse(bytes, length, projectSource = forIndex) else
            JsonParser.parse(Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes, 0, length)).toString()).objectValue()
    } catch (error: CharacterCodingException) {
        throw InvalidReleaseException("index source is not UTF8", cause = error)
    } catch (error: IllegalArgumentException) {
        throw InvalidReleaseException("invalid index JSON", cause = error)
    }

    private fun integer(value: JsonValue): Long? = when (value) {
        is JsonValue.Integer -> value.value
        is JsonValue.Number -> try { BigDecimal(value.value).longValueExact() } catch (_: ArithmeticException) { null }
        else -> null
    }

    private fun demand(condition: Boolean) {
        if (!condition) throw InvalidReleaseException("index-v1.json does not match release")
    }

    private fun asciiWhitespace(byte: Byte): Boolean = byte == 32.toByte() || byte in 9..13

    private fun whitespace(handle: RandomAccessFile, start: Long, end: Long) {
        handle.seek(start)
        var remaining = end - start
        val buffer = ByteArray(65536)
        while (remaining > 0) {
            val count = handle.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
            demand(count > 0 && (0 until count).all { asciiWhitespace(buffer[it]) })
            remaining -= count
        }
    }

    private class LineBuffer : ByteArrayOutputStream() {
        fun bytes(): ByteArray = buf
        fun release() {
            reset()
            if (buf.size > 1048576) buf = ByteArray(8192)
        }
    }

    private fun eachLine(file: File, consume: (ByteArray, Int, Long) -> Unit) = io(file) {
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(65536)
            val line = LineBuffer()
            var offset = 0L
            fun emit(terminated: Boolean) {
                val bytes = line.bytes()
                val originalLength = line.size()
                val length = if (terminated && originalLength > 0 && bytes[originalLength - 1] == 13.toByte()) originalLength - 1 else originalLength
                if ((0 until length).any { !asciiWhitespace(bytes[it]) }) consume(bytes, length, offset)
                offset += originalLength + if (terminated) 1L else 0L
                line.release()
            }
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                var start = 0
                for (i in 0 until count) if (buffer[i] == 10.toByte()) {
                    line.write(buffer, start, i - start)
                    emit(true)
                    start = i + 1
                }
                line.write(buffer, start, count - start)
            }
            emit(false)
        }
    }

    internal fun invalidate(path: File?, logger: ((String) -> Unit)?) {
        if (path != null) try {
            Files.deleteIfExists(path.toPath())
        } catch (_: IOException) {
            logger?.invoke("opentideconstants: cannot remove index-v1.json")
        }
    }

    private fun writeIndex(path: File, bytes: ByteArray) {
        val target = path.absoluteFile.toPath()
        val temporary = Files.createTempFile(target.parent, ".index-", ".tmp")
        try {
            FileOutputStream(temporary.toFile()).use { it.write(bytes); it.fd.sync() }
            Files.move(temporary, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temporary)
        }
    }

    internal fun <T> io(file: File, block: () -> T): T = try {
        block()
    } catch (error: IOException) {
        throw FileException("cannot read ${file.path}", mapOf("path" to file.path), error)
    }
}

// Local and future compressed readers can share the same release lifetime hook.
internal interface StationSource : AutoCloseable {
    fun read(id: String): JsonValue
}

/** A station source that can read records ahead of the reads that need them. */
internal interface RecordPrefetcher {
    /** Reads the uncached records of these stations, several at once. Best effort: a record it cannot read is read,
     * and its error raised, by StationSource.read. */
    fun prefetch(ids: Collection<String>)
}

internal class StationIndex internal constructor(
    val document: JsonValue.Object,
    entries: List<IndexEntry>,
    val rebuilt: Boolean,
    private val file: File,
    private val indexPath: File?,
    private val foldName: (String) -> String,
    private val validateStation: (JsonValue.Object) -> Unit,
    private val logger: ((String) -> Unit)?
) : StationSource {
    val entries: List<IndexEntry> = immutableList(entries)
    private val byId = entries.associateBy { it.id }
    private val handle = Index.io(file) { RandomAccessFile(file, "r") }
    private var closed = false

    @Synchronized
    override fun read(id: String): JsonValue {
        if (closed) throw FileException("release is closed")
        val entry = byId[id] ?: return JsonValue.Null
        try {
            val bytes = Index.io(file) {
                handle.seek(entry.offset)
                ByteArray(entry.length).also { handle.readFully(it) }
            }
            val row = Index.parse(bytes, streamFull = true)
            validateStation(row)
            Index.compare(entry, row, entries, foldName, byId)
            return row
        } catch (error: OpenTideConstantsException) {
            Index.invalidate(indexPath, logger)
            throw error
        }
    }

    @Synchronized
    override fun close() {
        if (!closed) {
            closed = true
            Index.io(file) { handle.close() }
        }
    }
}


internal fun indexValueMatches(left: JsonValue, right: JsonValue): Boolean = when {
    left === JsonValue.Null || right === JsonValue.Null -> left === right
    left is JsonValue.Bool && right is JsonValue.Bool -> left.value == right.value
    left is JsonValue.Text && right is JsonValue.Text -> left.value == right.value
    left is JsonValue.Integer && right is JsonValue.Integer -> left.value == right.value
    left is JsonValue.Number && right is JsonValue.Number -> left.value == right.value
    left is JsonValue.Integer && right is JsonValue.Number -> right.value.isFinite() && BigDecimal.valueOf(left.value).compareTo(BigDecimal(right.value)) == 0
    left is JsonValue.Number && right is JsonValue.Integer -> indexValueMatches(right, left)
    left is JsonValue.Array && right is JsonValue.Array -> left.values.size == right.values.size && left.values.zip(right.values).all { (a, b) -> indexValueMatches(a, b) }
    left is JsonValue.Object && right is JsonValue.Object -> left.values.keys == right.values.keys && left.values.all { (key, value) -> indexValueMatches(value, right.values.getValue(key)) }
    else -> false
}
