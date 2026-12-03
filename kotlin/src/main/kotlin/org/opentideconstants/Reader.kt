package org.opentideconstants

import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.security.MessageDigest
import java.time.Instant
import java.time.DateTimeException
import java.time.LocalDateTime
import java.time.ZoneOffset
import java.util.Collections
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.zip.GZIPInputStream

// Eager local formats share validation and immutable storage. Streaming uses a separate index path.
internal object Reader {
    private val stampPattern = Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?")
    private val versionPattern = Regex("(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)")

    fun openFile(file: String, mode: Mode, historicalOffsetsPolicy: String, commercialOnly: Boolean, commercialBasis: String,
        indexPath: File? = null, fileInfoOverride: List<FileInfo>? = null, verifySidecar: Boolean = true): OpenTideConstants {
        val path = File(file)
        if (!Regex("OTC_${stampPattern.pattern}\\.(json|json.gz|jsonl|jsonl.gz)").matches(path.name)) {
            throw InvalidArgumentException("invalid filename")
        }
        if (mode == Mode.STREAM && !path.name.endsWith(".jsonl") && !path.name.endsWith(".jsonl.gz")) {
            throw InvalidArgumentException("stream mode needs native JSONL and sidecars; choose eager for legacy JSON")
        }
        if (path.name.endsWith(".jsonl.gz")) {
            if (mode != Mode.STREAM) throw InvalidArgumentException("BGZF FILE requires stream mode")
            return openBgzf(path, historicalOffsetsPolicy, commercialOnly, commercialBasis)
        }
        val stamp = path.name.removePrefix("OTC_").substringBefore(".json")
        val directory = path.absoluteFile.parentFile
        val isLines = path.name.endsWith(".jsonl")
        val metaPath = if (isLines) File(path.parentFile, "OTC_$stamp.meta.json") else null
        val opened = listOfNotNull(path, metaPath)
        // File existence precedes manifest parsing, with data before metadata.
        for (entry in opened) {
            if (!entry.exists()) throw FileException("cannot read ${entry.path}", mapOf("path" to entry.path))
        }
        val sidecar = File(directory, "OTC_$stamp.sha256")
        val hashes = if (verifySidecar && sidecar.exists()) checksums(decode(read(sidecar))) else null
        val jsonPath = if (path.name.endsWith(".json.gz")) File(path.parentFile, path.name.removeSuffix(".gz")) else null
        if (hashes != null) {
            // Require all rows before hashing, including the decompressed JSON row.
            for (entry in opened + listOfNotNull(jsonPath)) {
                if (entry.name !in hashes) throw ChecksumException("not listed", mapOf("file" to entry.path))
            }
        }
        if (mode == Mode.STREAM && hashes != null) verifyFileDigest(path, hashes.getValue(path.name))
        val contents = opened.filterNot { mode == Mode.STREAM && it == path }.associateWith { entry ->
            read(entry).also { bytes -> hashes?.get(entry.name)?.let { verifyDigest(entry, bytes, it) } }
        }
        val files = fileInfoOverride ?: (hashes?.keys ?: opened.map { it.name }).sorted().map { name ->
            val entry = File(directory, name)
            FileInfo(name, null, if (entry.exists()) entry.length() else null, hashes?.get(name))
        }
        val release = if (metaPath != null) {
            val metadata = parse(contents.getValue(metaPath)).objectValue()
            val indexFactory: (() -> IndexedSource)? = if (mode == Mode.STREAM) {
                {
                    val index = Index.prepare(path, NameFold::fold,
                        { row -> StationValidation.validate(row, metadata) },
                        { entries -> StationLinks.validate(metadata, entries, historicalOffsetsPolicy) },
                        indexPath = indexPath, expectedSha256 = hashes?.get(path.name), projectSourceForValidation = true)
                    IndexedSource(index, index.entries)
                }
            } else null
            materialize(metadata, files, historicalOffsetsPolicy, commercialOnly, commercialBasis, indexFactory) {
                // Only ASCII blank lines are ignored. Other whitespace remains JSON input.
                decode(contents.getValue(path)).split('\n').filterNot { line -> line.all { it in " \t\r\u000b\u000c" } }
                    .map { line -> parse(line) }
            }
        } else {
            val bytes = contents.getValue(path)
            val documentBytes = if (jsonPath == null) bytes else gunzip(bytes).also { json ->
                hashes?.get(jsonPath.name)?.let { verifyDigest(jsonPath, json, it) }
            }
            materialize(parse(documentBytes).objectValue(), files, historicalOffsetsPolicy, commercialOnly, commercialBasis)
        }
        release.openedFiles = immutableList(opened)
        return OpenTideConstants(release, if (hashes == null) LoadedFrom.FILE_UNVERIFIED else LoadedFrom.FILE, null, null)
    }

    private data class IndexedSource(val source: StationSource, val entries: List<IndexEntry>)

    /** At most this many Range requests at once while station records are read ahead. */
    private const val PREFETCH_CONCURRENCY = 8

    private fun openBgzf(path: File, historicalOffsetsPolicy: String, commercialOnly: Boolean, commercialBasis: String): OpenTideConstants {
        val stamp = path.name.removePrefix("OTC_").removeSuffix(".jsonl.gz")
        val directory = path.absoluteFile.parentFile
        val hashes = checksums(decode(read(File(directory, "OTC_$stamp.sha256"))))
        val expected = hashes[path.name] ?: throw ChecksumException("not listed", mapOf("file" to path.path))
        verifyFileDigest(path, expected)
        val files = hashes.keys.sorted().map { name ->
            val file = File(directory, name)
            FileInfo(name, null, if (file.exists()) file.length() else null, hashes[name])
        }
        val release = materializeBgzf(path, files, historicalOffsetsPolicy, commercialOnly, commercialBasis)
        release.openedFiles = immutableList(listOf(path) + bgzfBootstrapFiles(path, stamp))
        return OpenTideConstants(release, LoadedFrom.FILE, null, null)
    }

    internal fun openRemoteBgzf(path: File, files: List<FileInfo>, historicalOffsetsPolicy: String,
        commercialOnly: Boolean, commercialBasis: String, cache: Cache, stamp: String,
        archiveUrl: String, timeout: Double, userAgent: String?, offline: Boolean, proxy: String? = null, caFile: String? = null): Release {
        val bgzf = Bgzf(path, archiveUrl, timeout, userAgent, proxy, caFile)
        return materializeBgzf(path, files, historicalOffsetsPolicy, commercialOnly, commercialBasis,
            bgzf, cache, stamp, offline).also { it.openedFiles = immutableList(bgzfBootstrapFiles(path, stamp)) }
    }

    private fun bgzfBootstrapFiles(path: File, stamp: String): List<File> {
        val parent = path.absoluteFile.parentFile
        return listOf("OTC_$stamp.station-index.json.gz", "OTC_$stamp.index-v1.json.gz",
            "OTC_$stamp.meta.json", "OTC_$stamp.jsonl.gz.gzi").map { File(parent, it) }
    }

    private fun materializeBgzf(path: File, files: List<FileInfo>, historicalOffsetsPolicy: String,
        commercialOnly: Boolean, commercialBasis: String, bgzf: Bgzf = Bgzf(path),
        cache: Cache? = null, stamp: String? = null, offline: Boolean = false): Release {
        try {
            val entries = bgzf.entries
            Index.validateRows(entries, NameFold::fold)
            val resolved = Index.resolveKinds(entries)
            entries.zip(resolved).forEach { (entry, actual) ->
                if (!indexValueMatches(entry.summary["kind"], actual.summary["kind"])) throw InvalidReleaseException("invalid BGZF station kind")
            }
            StationLinks.validate(bgzf.metadata, entries, historicalOffsetsPolicy)
            val byId = entries.associateBy { it.id }
            val source = object : StationSource, RecordPrefetcher {
                fun validated(id: String, row: JsonValue): JsonValue {
                    if (row !== JsonValue.Null) {
                        val station = row.objectValue()
                        StationValidation.validate(station, bgzf.metadata)
                        Index.compare(byId.getValue(id), station, entries, NameFold::fold, byId)
                    }
                    return row
                }
                override fun read(id: String): JsonValue {
                    fun validate(row: JsonValue): JsonValue = validated(id, row)
                    if (cache == null) return validate(bgzf.read(id))
                    val info = bgzf.recordInfo(id) ?: return JsonValue.Null
                    val bytes = cache.stationRecord(stamp!!, info.first, info.second, offline) {
                        val acquired = bgzf.readBytes(id) ?: throw InvalidReleaseException("missing BGZF record")
                        validate(Index.parse(acquired, streamFull = true))
                        acquired
                    }
                    return validate(Index.parse(bytes, streamFull = true))
                }
                override fun prefetch(ids: Collection<String>) {
                    if (cache == null || offline) return
                    val missing = ids.distinct().mapNotNull { id -> bgzf.recordInfo(id)?.let { id to it } }
                        .filter { (_, info) -> !cache.hasStationRecord(stamp!!, info.first) }
                    if (missing.isEmpty()) return
                    val pool = Executors.newFixedThreadPool(minOf(PREFETCH_CONCURRENCY, missing.size)) { task ->
                        Thread(task, "opentideconstants-prefetch").apply { isDaemon = true }
                    }
                    try {
                        val reads = missing.map { (id, _) -> pool.submit<ByteArray?> { bgzf.fetchRemote(id) } }
                        for ((index, read) in reads.withIndex()) {
                            val (id, info) = missing[index]
                            val bytes = try {
                                read.get()
                            } catch (error: InterruptedException) {
                                // The query was cancelled: stop the other reads and keep the interrupt.
                                reads.forEach { it.cancel(true) }
                                Thread.currentThread().interrupt()
                                throw NetworkException("station record prefetch interrupted", cause = error)
                            } catch (_: ExecutionException) {
                                null // best effort: read() reads this record again and raises its error
                            } ?: continue
                            try {
                                cache.stationRecord(stamp!!, info.first, info.second, offline) {
                                    validated(id, Index.parse(bytes, streamFull = true))
                                    bytes
                                }
                            } catch (_: OpenTideConstantsException) {
                                // best effort: read() checks and caches this record again and raises its error
                            }
                        }
                    } finally {
                        pool.shutdownNow()
                    }
                }
                override fun close() = bgzf.close()
            }
            return materialize(bgzf.metadata, files, historicalOffsetsPolicy, commercialOnly, commercialBasis,
                { IndexedSource(source, entries) }) { emptyList() }
        } catch (error: Throwable) {
            bgzf.close()
            throw error
        }
    }

    private fun verifyFileDigest(path: File, expected: String?) {
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            path.inputStream().use { input ->
                val buffer = ByteArray(65536)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
        } catch (error: IOException) {
            throw FileException("cannot read ${path.path}", mapOf("path" to path.path), error)
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it) }
        if (expected != null && actual != expected) throw ChecksumException("checksum mismatch", mapOf("file" to path.path, "expected" to expected, "actual" to actual))
    }

    private fun verifyDigest(path: File, bytes: ByteArray, expected: String) {
        val actual = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        if (actual != expected) {
            throw ChecksumException("checksum mismatch", mapOf("file" to path.path, "expected" to expected, "actual" to actual))
        }
    }

    private fun gunzip(bytes: ByteArray): ByteArray = try {
        GZIPInputStream(bytes.inputStream()).use { it.readBytes() }
    } catch (error: IOException) {
        throw InvalidReleaseException("invalid gzip", cause = error)
    }

    private fun parse(bytes: ByteArray): JsonValue = parse(decode(bytes))

    private fun parse(text: String): JsonValue = try {
        JsonParser.parse(text)
    } catch (error: IllegalArgumentException) {
        throw InvalidReleaseException("invalid JSON", cause = error)
    }

    private fun read(path: File): ByteArray = try {
        path.readBytes()
    } catch (error: IOException) {
        throw FileException("cannot read ${path.path}", mapOf("path" to path.path), error)
    }

    private fun decode(bytes: ByteArray): String = try {
        Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
    } catch (error: CharacterCodingException) {
        throw InvalidReleaseException("input is not UTF8", cause = error)
    }

    private fun checksums(text: String): Map<String, String> {
        val result = linkedMapOf<String, String>()
        for (line in text.lines()) {
            if (line.isBlank()) continue
            val parts = line.split(Regex("[ \\t]+"), limit = 2)
            if (parts.size != 2) throw InvalidReleaseException("invalid checksum row")
            val digest = parts[0]
            val name = parts[1].trim().trim('*')
            val evidence = Regex("evidence/sha256/[0-9a-f]{64}\\.json").matches(name)
            if (!Regex("[a-fA-F0-9]{64}").matches(digest) || name.isEmpty() ||
                name == "." || name == ".." || '\\' in name || '\u0000' in name ||
                Regex("^[A-Za-z]:").containsMatchIn(name) || ('/' in name && !evidence) || name in result) {
                throw InvalidReleaseException("invalid/duplicate checksum row")
            }
            result[name] = digest.lowercase()
        }
        if (result.isEmpty()) throw InvalidReleaseException("no valid checksum rows")
        return result
    }

    fun materialize(document: JsonValue.Object, files: List<FileInfo>, historicalOffsetsPolicy: String,
        commercialOnly: Boolean = false, commercialBasis: String = "strict"): Release =
        materialize(document, files, historicalOffsetsPolicy, commercialOnly, commercialBasis, null) { document["stations"].arrayValue() }

    private fun materialize(
        document: JsonValue.Object,
        files: List<FileInfo>,
        historicalOffsetsPolicy: String,
        commercialOnly: Boolean,
        commercialBasis: String,
        indexFactory: (() -> IndexedSource)?,
        stationRows: () -> List<JsonValue>
    ): Release {
        val meta = document["release"].objectValue()
        val createdText = meta["created"].optionalText()
        val sources = if (meta["source_versions"] === JsonValue.Null) emptyMap() else
            meta["source_versions"].objectValue().values.mapValues { it.value.requiredText() }
        val format = document["format_version"].requiredText()
        if (!versionPattern.matches(format)) throw InvalidReleaseException("invalid format version")
        if (format.substringBefore('.').toIntOrNull() !in SUPPORTED_FORMAT_MAJORS) {
            throw UnsupportedFormatException("unsupported format $format")
        }
        val minimum = meta["min_reader_version"].requiredText()
        if (!versionPattern.matches(minimum)) throw InvalidReleaseException("invalid min_reader_version")
        val major = minimum.substringBefore('.').toBigInteger()
        val minor = minimum.substringAfter('.').toBigInteger()
        val supportedMajor = SUPPORTED_FORMAT_VERSION.substringBefore('.').toBigInteger()
        val supportedMinor = SUPPORTED_FORMAT_VERSION.substringAfter('.').toBigInteger()
        if (major > supportedMajor || (major == supportedMajor && minor > supportedMinor)) {
            throw ReaderTooOldException("needs reader $minimum; SDK reads $SUPPORTED_FORMAT_VERSION")
        }
        val stamp = meta["datestamp"].requiredText()
        if (!stampPattern.matches(stamp)) throw InvalidReleaseException("invalid datestamp")
        val created = createdText?.let { parseCreated(it) }
        val conventions = document["conventions"].arrayValue().map { convention(it.objectValue()) }
        val licences = document["licences"].arrayValue().map { licence(it.objectValue()) }
        if (conventions.map { it.conventionId }.distinct().size != conventions.size ||
            licences.map { it.licenceId }.distinct().size != licences.size) {
            throw InvalidReleaseException("duplicate convention or licence")
        }
        val source = indexFactory?.invoke()
        try {
            val documents = linkedMapOf<String, JsonValue.Object>()
            val rows = if (source == null) stationRows() else source.entries.map { it.summary }
            for (row in rows) {
                val station = row.objectValue()
                val id = station["station_id"].requiredText()
                if (source == null && documents.put(id, station) != null) throw InvalidReleaseException("duplicate station id")
            }
            if (source == null) documents.values.forEach { StationValidation.validate(it, document) }
            val active = rows.map { it.objectValue() }.filter { (it["status"].optionalText() ?: "active") == "active" }
            val entries = source?.entries ?: Index.resolveKinds(rows.map { row ->
                IndexEntry(Index.project(row.objectValue(), 0, 0, NameFold::fold), 0, 0)
            })
            if (source == null) StationLinks.validate(document, entries, historicalOffsetsPolicy)
            val sets = active.flatMap { it[if (source == null) "constant_sets" else "sets"].optionalArray() }
            val names = sets.flatMap { it["constituents"].optionalArray() }.map { if (source == null) it["name"].requiredText() else it.requiredText() }.distinct().sorted()
            val concept = meta["concept_doi"].optionalText()
            val versionDoi = meta["zenodo_version_doi"].optionalText()
            val link = concept?.takeIf { it.isNotEmpty() }?.let { "https://doi.org/$it" }
                ?: "https://data.opentideconstants.org/OTC_$stamp.json"
            val versionLink = versionDoi?.takeIf { it.isNotEmpty() }?.let { " (version DOI: https://doi.org/$it)" } ?: ""
            return Release(
                datestamp = stamp, created = created, formatVersion = format,
                zenodoVersionDoi = versionDoi, conceptDoi = concept, sourceVersions = immutableMap(sources),
                buildCommit = meta["build_commit"].optionalText(), changelogUrl = meta["changelog_url"].optionalText(),
                files = immutableList(files), conventions = immutableList(conventions), licences = immutableList(licences),
                constituentNames = immutableList(names), stats = null,
                stationCount = active.size, tombstoneCount = rows.count { it["status"].optionalText() == "removed" },
                citation = "OpenTideConstants contributors (${stamp.take(4)}). OpenTideConstants, release $stamp [Data set]. $link$versionLink",
                historicalOffsetsPolicy = historicalOffsetsPolicy,
                commercialOnly = commercialOnly, commercialBasis = commercialBasis,
                document = if (source == null) JsonValue.Object(document.values + ("stations" to JsonValue.Array(rows))) else document,
                documents = immutableMap(documents), stationSource = source?.source, stationEntries = entries
            )
        } catch (error: Throwable) {
            source?.source?.close()
            throw error
        }
    }

    private fun convention(raw: JsonValue.Object): Convention = Convention(
        raw["convention_id"].requiredText(),
        PhaseReference.entries.firstOrNull { it.value == raw["phase_reference"].optionalText() } ?: PhaseReference.OTHER,
        raw["utc_offset_hours"].optionalNumber(), raw["v0_model"].optionalText() ?: "",
        NodalHandling.entries.firstOrNull { it.value == raw["nodal_handling"].optionalText() } ?: NodalHandling.OTHER,
        raw["nodal_formula_ids"].nullable(), raw["constituent_table_version"].optionalText() ?: "",
        raw["tables_sha256"].optionalText(), (raw.values["canary"] ?: raw["validation"]).nullable(), raw
    )

    private fun licence(raw: JsonValue.Object): Licence {
        val commercial = (raw["commercial_use"] as? JsonValue.Bool)?.value
            ?: throw InvalidReleaseException("licence needs commercial_use")
        for (key in listOf("restriction", "terms_url")) {
            if (key in raw.values) raw[key].requiredText()
        }
        if (!commercial) {
            for (key in listOf("restriction", "terms_url", "spdx")) raw[key].requiredText()
        }
        return Licence(
            raw["licence_id"].requiredText(), raw["spdx"].optionalText() ?: "", raw["provider"].optionalText() ?: "",
            raw["citation"].optionalText(), raw["attribution"].requiredText(), raw["url"].optionalText(),
            commercial, raw["restriction"].optionalText(), raw["terms_url"].optionalText(), raw
        )
    }

    private fun parseCreated(text: String): Instant {
        val match = Regex("([0-9]{4})-([0-9]{2})-([0-9]{2})[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\\.[0-9]+)?([Zz]|[+-][0-9]{2}:?[0-9]{2})?")
            .matchEntire(text) ?: throw InvalidReleaseException("invalid created time")
        val parts = match.groupValues
        try {
            val year = parts[1].toInt()
            if (year == 0) throw InvalidReleaseException("invalid created time")
            val nanos = parts[7].removePrefix(".").padEnd(9, '0').take(9).toInt()
            val local = LocalDateTime.of(year, parts[2].toInt(), parts[3].toInt(), parts[4].toInt(), parts[5].toInt(), parts[6].toInt(), nanos)
            val zone = parts[8]
            var offset = 0L
            if (zone.startsWith('+') || zone.startsWith('-')) {
                val digits = zone.substring(1).replace(":", "")
                val hours = digits.take(2).toInt()
                val minutes = digits.takeLast(2).toInt()
                if (hours > 23 || minutes > 59) throw InvalidReleaseException("invalid created offset")
                offset = (hours * 3600L + minutes * 60L) * if (zone.startsWith('-')) -1 else 1
            }
            val instant = local.toInstant(ZoneOffset.UTC).minusSeconds(offset)
            if (instant.atOffset(ZoneOffset.UTC).year !in 1..9999) throw InvalidReleaseException("created time out of range")
            return instant
        } catch (error: DateTimeException) {
            throw InvalidReleaseException("invalid created time", cause = error)
        }
    }

}

internal fun <T> immutableList(values: Collection<T>): List<T> = Collections.unmodifiableList(ArrayList(values))
internal fun <K, V> immutableMap(values: Map<K, V>): Map<K, V> = Collections.unmodifiableMap(LinkedHashMap(values))
internal operator fun JsonValue.get(key: String): JsonValue = (this as? JsonValue.Object)?.values?.get(key) ?: JsonValue.Null
internal fun JsonValue.nullable(): JsonValue? = if (this === JsonValue.Null) null else this
internal fun JsonValue.objectValue(): JsonValue.Object = this as? JsonValue.Object ?: throw InvalidReleaseException("expected object")
internal fun JsonValue.arrayValue(): List<JsonValue> = (this as? JsonValue.Array)?.values ?: throw InvalidReleaseException("expected array")
internal fun JsonValue.optionalArray(): List<JsonValue> = if (this === JsonValue.Null) emptyList() else arrayValue()
internal fun JsonValue.requiredText(): String = (this as? JsonValue.Text)?.value ?: throw InvalidReleaseException("expected string")
internal fun JsonValue.optionalText(): String? = if (this === JsonValue.Null) null else requiredText()
internal fun JsonValue.optionalNumber(): Double? = when (this) {
    JsonValue.Null -> null
    is JsonValue.Integer -> value.toDouble()
    is JsonValue.Number -> value
    else -> throw InvalidReleaseException("expected number")
}
