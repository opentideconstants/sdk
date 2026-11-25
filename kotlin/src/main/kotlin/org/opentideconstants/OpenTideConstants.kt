// Generated from conformance/api.json.
@file:Suppress("UNUSED_PARAMETER")

package org.opentideconstants

import java.time.Instant
import java.time.ZonedDateTime
import java.lang.ref.WeakReference
import kotlinx.coroutines.sync.withLock

class OpenTideConstants internal constructor(
    release: Release,
    loadedFrom: LoadedFrom,
    lastError: OpenTideConstantsException?,
    newerFormatMajor: Long?
) : AutoCloseable {
    @Volatile private var activeRelease = release
    @Volatile private var activeLoadedFrom = loadedFrom
    @Volatile private var activeLastError = lastError
    @Volatile private var activeNewerMajor = newerFormatMajor
    val release: Release get() = activeRelease
    val loadedFrom: LoadedFrom get() = activeLoadedFrom
    val lastError: OpenTideConstantsException? get() = activeLastError
    val newerFormatMajor: Long? get() = activeNewerMajor
    private val stateLock = Any()
    private val heldReleases = mutableListOf<WeakReference<Release>>()
    private var clientClosed = false
    private val updateLock: Any = kotlinx.coroutines.sync.Mutex()
    private var updateMode: Mode = Mode.STREAM
    private var updatePinned = false
    private var autoUpdateEnabled = false
    private var autoUpdateIntervalNanos = 0L
    private var lastAutoCheck = System.nanoTime()
    private var autoUpdateLogger: ((String) -> Unit)? = null
    private var activeAutoJob: Any? = null
    private var cache = Cache(ClientOptions.cacheRoot(null))
    internal fun setCacheRoot(root: String?) { cache = Cache(ClientOptions.cacheRoot(root)) }
    internal var catalogContext = CatalogContext(DEFAULT_BASE_URL, 60.0, null, false, OnNetworkError.USE_CACHE)

    internal fun configureAutoUpdate(enabled: Boolean, interval: Double, logger: ((String) -> Unit)?) {
        synchronized(stateLock) {
            autoUpdateEnabled = enabled
            autoUpdateIntervalNanos = (interval * 1_000_000_000.0).coerceAtMost(Long.MAX_VALUE.toDouble()).toLong()
            autoUpdateLogger = logger
            lastAutoCheck = System.nanoTime()
        }
    }

    internal fun markUpdateChecked() { synchronized(stateLock) { lastAutoCheck = System.nanoTime() } }

    private fun queryRelease(): Release {
        release.checkOpen()
        val job = synchronized(stateLock) {
            val now = System.nanoTime()
            if (!autoUpdateEnabled || updatePinned || catalogContext.offline || clientClosed || now - lastAutoCheck < autoUpdateIntervalNanos) null
            else {
                lastAutoCheck = now
                kotlinx.coroutines.Job().also { activeAutoJob = it }
            }
        }
        if (job != null) {
            try {
                kotlinx.coroutines.runBlocking(kotlinx.coroutines.Dispatchers.IO + job) { update() }
            } catch (error: OpenTideConstantsException) {
                synchronized(stateLock) { if (!clientClosed) activeLastError = error }
                autoUpdateLogger?.invoke("opentideconstants: automatic update failed")
            } catch (error: kotlinx.coroutines.CancellationException) {
                release.checkOpen()
                throw error
            } finally {
                synchronized(stateLock) { if (activeAutoJob === job) activeAutoJob = null }
            }
        }
        return release.also { it.checkOpen() }
    }

    internal fun clearLastError() { synchronized(stateLock) { activeLastError = null } }
    internal fun configureUpdate(mode: Mode, pinned: Boolean) { updateMode = mode; updatePinned = pinned }
    internal fun cacheForUpdate(): Cache = cache
    internal fun cacheRootForUpdate(): String = cache.root.path
    internal fun lockForUpdate() = updateLock
    internal fun modeForUpdate() = updateMode
    internal fun pinnedForUpdate() = updatePinned
    internal fun installUpdate(old: Release, plan: UpdateResult, replacement: OpenTideConstants) {
        synchronized(stateLock) {
            if (clientClosed) {
                replacement.close()
                throw FileException("the release is closed")
            }
            Update.complete(old, plan, replacement)
            heldReleases.removeAll { it.get() == null }
            heldReleases.add(WeakReference(old))
            activeRelease = replacement.release
            activeLoadedFrom = replacement.loadedFrom
            activeLastError = null
        }
    }
    internal fun updateNewerMajor(value: Long?) { synchronized(stateLock) { activeNewerMajor = value } }

    suspend fun releases(): List<ReleaseInfo> { release.checkOpen(); return CatalogOperations.releases(cache, catalogContext) }

    suspend fun latest(): ReleaseInfo = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        release.checkOpen()
        val info = try { CatalogOperations.latest(cacheForUpdate(), catalogContext) }
        catch (error: OpenTideConstantsException) {
            if (error is UnsupportedFormatException || error is ReaderTooOldException) clearLastError()
            throw error
        }
        clearLastError()
        info
    }

    suspend fun checkForUpdate(): ReleaseInfo? = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        val current = release
        current.checkOpen()
        val latest = try { latest() } catch (error: OpenTideConstantsException) {
            if (error is UnsupportedFormatException || error is ReaderTooOldException) refreshNewerMajor()
            throw error
        }
        refreshNewerMajor()
        Update.check(current, latest)
    }

    internal suspend fun refreshNewerMajor() = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        try { updateNewerMajor(CatalogOperations.newerMajor(cacheForUpdate(), catalogContext)) }
        catch (_: OpenTideConstantsException) { }
    }

    suspend fun update(): UpdateResult = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        (lockForUpdate() as kotlinx.coroutines.sync.Mutex).withLock {
            val current = release
            val context = catalogContext
            Update.validate(current, pinnedForUpdate(), context.offline)
            val target = try { CatalogOperations.latestTarget(cacheForUpdate(), context) }
            catch (error: OpenTideConstantsException) {
                if (error is UnsupportedFormatException || error is ReaderTooOldException) clearLastError()
                throw error
            }
            clearLastError()
            val plan = Update.plan(current, CatalogOperations.materialize(target), pinnedForUpdate(), context.offline)
            if (!plan.updated) { markUpdateChecked(); return@withLock plan }
            val replacementContext = context.copy(autoUpdate = false, updateInterval = 86400.0, logger = null)
            val replacement = RemoteClient.openRemoteJsonl("latest", context.policy, context.baseUrl, context.timeout,
                context.userAgent, cacheRootForUpdate(), modeForUpdate(), current.historicalOffsetsPolicy,
                current.commercialOnly, current.commercialBasis, replacementContext, target)
            installUpdate(current, plan, replacement)
            markUpdateChecked()
            plan
        }
    }

    suspend fun download(release: String = "latest", to: String, formats: List<Format> = listOf(Format.JSONL), overwrite: Boolean = false): List<String> {
        this.release.checkOpen()
        return DownloadOperations.run(cache, catalogContext, release, to, formats, overwrite)
    }

    fun verify(): Boolean {
        release.checkOpen()
        val sourceCache = if (loadedFrom == LoadedFrom.FILE || loadedFrom == LoadedFrom.FILE_UNVERIFIED) null else cache
        return Verify.release(release.datestamp, release.openedFiles, sourceCache)
    }

    fun cachedReleases(): List<String> {
        release.checkOpen()
        return cache.cachedReleases()
    }

    internal fun pruneCache(keep: Long): List<String> {
        release.checkOpen()
        val protectedStamp = if (loadedFrom == LoadedFrom.FILE || loadedFrom == LoadedFrom.FILE_UNVERIFIED) null else release.datestamp
        return cache.prune(keep, protectedStamp)
    }

    suspend fun prune(keep: Long = 3): List<String> = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        pruneCache(keep)
    }

    override fun close() {
        synchronized(stateLock) {
            if (!clientClosed) {
                clientClosed = true
                (activeAutoJob as? kotlinx.coroutines.Job)?.cancel()
                heldReleases.forEach { it.get()?.close() }
                activeRelease.close()
            }
        }
    }

    fun station(stationId: String): Station? = queryRelease().station(stationId = stationId)

    fun requireStation(stationId: String): Station = queryRelease().requireStation(stationId = stationId)

    fun tombstone(stationId: String): Tombstone? = queryRelease().tombstone(stationId = stationId)

    fun stationByAlias(system: String, aliasId: String): Station? = queryRelease().stationByAlias(system = system, aliasId = aliasId)

    fun stations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = queryRelease().stations(country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun iterStations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Iterator<Station> = queryRelease().iterStations(country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun search(name: String, limit: Long? = null, match: String? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = queryRelease().search(name = name, limit = limit, match = match, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun bbox(south: Double, west: Double, north: Double, east: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = queryRelease().bbox(south = south, west = west, north = north, east = east, limit = limit, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun near(lat: Double, lon: Double, radiusKm: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Nearby> = queryRelease().near(lat = lat, lon = lon, radiusKm = radiusKm, limit = limit, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun nearest(lat: Double, lon: Double, maxKm: Double? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Nearby? = queryRelease().nearest(lat = lat, lon = lon, maxKm = maxKm, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun referenceStation(station: Station): Station? = queryRelease().referenceStation(station = station)

    fun subordinatesOf(station: Station): List<Station> = queryRelease().subordinatesOf(station = station)

    fun attribution(stations: List<Station>? = null): String = queryRelease().attribution(stations = stations)

    fun heights(station: Station, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = queryRelease().heights(station = station, start = start, stop = stop, stepS = stepS, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun heights(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = queryRelease().heights(stationId = stationId, start = start, stop = stop, stepS = stepS, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun heightsAt(station: Station, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = queryRelease().heightsAt(station = station, times = times, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun heightsAt(stationId: String, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = queryRelease().heightsAt(stationId = stationId, times = times, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun extremes(station: Station, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList = queryRelease().extremes(station = station, start = start, stop = stop, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun extremes(stationId: String, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList = queryRelease().extremes(stationId = stationId, start = start, stop = stop, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun currents(station: Station, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries = queryRelease().currents(station = station, start = start, stop = stop, stepS = stepS, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun currents(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries = queryRelease().currents(stationId = stationId, start = start, stop = stop, stepS = stepS, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun currentEvents(station: Station, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList = queryRelease().currentEvents(station = station, start = start, stop = stop, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun currentEvents(stationId: String, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList = queryRelease().currentEvents(stationId = stationId, start = start, stop = stop, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun datums(station: Station, setId: String? = null, allSets: Boolean = false): DatumsResult = queryRelease().datums(station = station, setId = setId, allSets = allSets)

    fun datums(stationId: String, setId: String? = null, allSets: Boolean = false): DatumsResult = queryRelease().datums(stationId = stationId, setId = setId, allSets = allSets)

    fun ranges(station: Station, setId: String? = null): Ranges = queryRelease().ranges(station = station, setId = setId)

    fun ranges(stationId: String, setId: String? = null): Ranges = queryRelease().ranges(stationId = stationId, setId = setId)

    fun astroTable(id: String? = null): AstroTable? = queryRelease().astroTable(id = id)

    fun datumSources(station: Station, setId: String? = null): DatumSources = queryRelease().datumSources(station = station, setId = setId)

    fun datumSources(stationId: String, setId: String? = null): DatumSources = queryRelease().datumSources(stationId = stationId, setId = setId)

    companion object {
        suspend fun open(release: String? = null, file: String? = null, cacheDir: String? = null, offline: Boolean? = null, mode: Mode = Mode.STREAM, baseUrl: String? = null, timeout: Double? = null, proxy: String? = null, caFile: String? = null, userAgent: String? = null, onNetworkError: OnNetworkError? = null, autoUpdate: Boolean = false, updateInterval: Double = 86400.0, logger: ((String) -> Unit)? = null, verifyOnOpen: Boolean = false, commercialOnly: Boolean = false, commercialBasis: String = "strict", historicalOffsetsPolicy: String = "fallback"): OpenTideConstants {
            if (userAgent?.any { it.code < 0x20 || it.code in 0x7f..0x9f || it.code > 0xff } == true) {
                throw InvalidArgumentException("user_agent contains a control or non-Latin-1 character")
            }
            if (mode == Mode.OTHER || commercialBasis !in listOf("strict", "as_published_upstream") ||
                historicalOffsetsPolicy !in listOf("fallback", "exclude") ||
                (timeout != null && (!timeout.isFinite() || timeout !in 0.001..1e6)) ||
                !updateInterval.isFinite() || updateInterval <= 0 || onNetworkError == OnNetworkError.OTHER) {
                throw InvalidArgumentException("invalid option")
            }
            val effectiveCaFile = caFile ?: System.getenv("SSL_CERT_FILE")?.takeIf { it.isNotEmpty() }
            if (effectiveCaFile != null) kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                Http.validateCaFile(effectiveCaFile)
            }
            val effectiveOffline = offline == true || System.getenv("OPENTIDECONSTANTS_OFFLINE")
                ?.trim()?.lowercase(java.util.Locale.ROOT) in listOf("1", "true", "yes", "on")
            val effectiveBaseUrl = baseUrl?.takeIf { it.isNotEmpty() }
                ?: System.getenv("OPENTIDECONSTANTS_BASE_URL")?.takeIf { it.isNotEmpty() }
                ?: DEFAULT_BASE_URL
            if (file == null) {

                if (effectiveOffline) return RemoteClient.openOffline(release, cacheDir, mode, historicalOffsetsPolicy, commercialOnly, commercialBasis,
                    CatalogContext(effectiveBaseUrl, timeout ?: 60.0, userAgent, true, onNetworkError ?: OnNetworkError.USE_CACHE, proxy, effectiveCaFile, autoUpdate, updateInterval, logger, verifyOnOpen))
                return RemoteClient.openRemoteJsonl(release ?: "latest", onNetworkError ?: OnNetworkError.USE_CACHE, effectiveBaseUrl, timeout ?: 60.0, userAgent, cacheDir,
                        mode, historicalOffsetsPolicy, commercialOnly, commercialBasis,
                        CatalogContext(effectiveBaseUrl, timeout ?: 60.0, userAgent, false, onNetworkError ?: OnNetworkError.USE_CACHE, proxy, effectiveCaFile, autoUpdate, updateInterval, logger, verifyOnOpen))
            }
            if ((release != null && release != "latest") || offline == true ||
                (onNetworkError != null && onNetworkError != OnNetworkError.USE_CACHE)) {
                throw InvalidArgumentException("file with release/offline/on_network_error")
            }
            if (proxy != null || caFile != null || userAgent != null) {
                throw UnsupportedOperationException("Additional client options are not implemented")
            }
            val uri = try { java.net.URI(effectiveBaseUrl) } catch (error: java.net.URISyntaxException) {
                throw InvalidArgumentException("invalid base URL", cause = error)
            }
            if (uri.scheme !in listOf("http", "https") || uri.host == null || uri.port > 65535) {
                throw InvalidArgumentException("invalid base URL")
            }
            return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                val client = Reader.openFile(file, mode, historicalOffsetsPolicy, commercialOnly, commercialBasis)
                client.setCacheRoot(cacheDir)
                client.configureUpdate(mode, true)
                client.configureAutoUpdate(autoUpdate, updateInterval, logger)
                client.catalogContext = CatalogContext(effectiveBaseUrl, timeout ?: 60.0, userAgent, effectiveOffline, onNetworkError ?: OnNetworkError.USE_CACHE, caFile = effectiveCaFile)
                client
            }
        }
    }
}

internal object RemoteClient {
    private fun receipt(stamp: String, directory: java.io.File, previous: JsonValue.Object?, files: Map<String, JsonValue>,
        release: Release, pointerDoi: String?): JsonValue.Object {
        val merged = linkedMapOf<String, JsonValue>()
        val oldFiles = previous?.get("files") as? JsonValue.Object
        for ((name, row) in oldFiles?.values.orEmpty()) {
            if (name != "OTC_$stamp.sha256" && row["sha256"].optionalText() != null && java.io.File(directory, name).isFile) {
                merged[name] = row
            }
        }
        merged.putAll(files)
        return JsonValue.Object(mapOf(
            "datestamp" to JsonValue.Text(stamp), "files" to JsonValue.Object(merged.toSortedMap()),
            "verified_at" to JsonValue.Text(Instant.now().toString()), "by" to JsonValue.Text("opentideconstants-kotlin/0.1.0"),
            "format_version" to JsonValue.Text(release.formatVersion),
            "min_reader_version" to release.document["release"]["min_reader_version"],
            "zenodo_version_doi" to (pointerDoi?.let { JsonValue.Text(it) } ?: previous?.get("zenodo_version_doi") ?: JsonValue.Null)
        ))
    }

    private fun notePointerDoi(cache: Cache, stamp: String, marker: JsonValue.Object, doi: String?): JsonValue.Object {
        if (doi == null || marker["zenodo_version_doi"].optionalText() == doi) return marker
        val updated = JsonValue.Object(marker.values + ("zenodo_version_doi" to JsonValue.Text(doi)))
        cache.atomicWrite(java.io.File(cache.releaseDir(stamp), ".verified"), CacheJson.encode(updated))
        return updated
    }

    suspend fun openOffline(selected: String?, cacheDir: String?, mode: Mode, historicalOffsetsPolicy: String,
        commercialOnly: Boolean, commercialBasis: String, context: CatalogContext): OpenTideConstants = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        val cache = Cache(ClientOptions.cacheRoot(cacheDir))
        val opened = if (selected == null || selected == "latest") {
            OfflineSelection.newest(cache, false,
                open = { stamp, marker -> openCached(cache, stamp, marker, cacheDir, mode, historicalOffsetsPolicy,
                    commercialOnly, commercialBasis, "", 60.0, null, true, verifyOnOpen = context.verifyOnOpen) },
                verify = { it.verify() }) ?: throw OfflineException("no cached release")
        } else {
            val marker = cache.verified(selected) ?: throw OfflineException("no cached release")
            openCached(cache, selected, marker, cacheDir, mode, historicalOffsetsPolicy, commercialOnly,
                commercialBasis, "", 60.0, null, true, verifyOnOpen = context.verifyOnOpen)
        }
        opened.also { it.catalogContext = context; it.configureUpdate(mode, selected != null && selected != "latest"); it.configureAutoUpdate(context.autoUpdate, context.updateInterval, context.logger) }
    }

    private fun openCached(cache: Cache, stamp: String, marker: JsonValue.Object, cacheDir: String?, mode: Mode,
        historicalOffsetsPolicy: String, commercialOnly: Boolean, commercialBasis: String,
        archiveUrl: String, timeout: Double, userAgent: String?, offline: Boolean, proxy: String? = null, caFile: String? = null,
        verifyOnOpen: Boolean = false): OpenTideConstants {
        val directory = cache.releaseDir(stamp)
        val archiveName = "OTC_$stamp.jsonl.gz"
        val rows = marker["files"].objectValue()
        val names = listOf("OTC_$stamp.station-index.json.gz", "OTC_$stamp.index-v1.json.gz",
            "$archiveName.gzi", "OTC_$stamp.meta.json")
        val release = if (mode == Mode.EAGER) {
            val json = "OTC_$stamp.json"
            val jsonl = "OTC_$stamp.jsonl"
            val meta = "OTC_$stamp.meta.json"
            fun usable(name: String): Boolean = rows[name]["sha256"].optionalText() != null && java.io.File(directory, name).isFile
            val selected = when {
                usable(json) -> listOf(json)
                usable(jsonl) && usable(meta) -> listOf(jsonl, meta)
                else -> throw OfflineException("cached release files unavailable")
            }
            for (name in selected) {
                val row = rows[name]
                val expectedSize = (row["size"] as? JsonValue.Integer)?.value ?: throw CacheException("invalid cached size")
                val file = java.io.File(directory, name)
                if (file.length() != expectedSize) throw ChecksumException("cached file size mismatch")
                if (verifyOnOpen) {
                    val digest = java.security.MessageDigest.getInstance("SHA-256")
                    try {
                        file.inputStream().use { input ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                val count = input.read(buffer)
                                if (count < 0) break
                                digest.update(buffer, 0, count)
                            }
                        }
                    } catch (error: java.io.IOException) { throw CacheException("cannot read cached file", cause = error) }
                    val actual = digest.digest().joinToString("") { "%02x".format(it) }
                    if (!actual.equals(row["sha256"].requiredText(), ignoreCase = true)) throw ChecksumException("cached file checksum mismatch")
                }
            }
            val files = rows.values.keys.sorted().map { name ->
                val row = rows[name]
                FileInfo(name, row["url"].optionalText(), row["size"].optionalNumber()?.toLong(),
                    row["sha256"].optionalText()?.lowercase(java.util.Locale.ROOT))
            }
            Reader.openFile(java.io.File(directory, selected.first()).path, mode, historicalOffsetsPolicy,
                commercialOnly, commercialBasis, fileInfoOverride = files, verifySidecar = false).release
        } else if (mode == Mode.STREAM && names.all { it in rows.values }) {
            for (name in names) {
                val row = rows[name]
                val expected = row["sha256"].requiredText()
                val expectedSize = (row["size"] as? JsonValue.Integer)?.value ?: throw CacheException("invalid cached size")
                val file = java.io.File(directory, name)
                val digest = java.security.MessageDigest.getInstance("SHA-256")
                var size = 0L
                try {
                    file.inputStream().use { input ->
                        val buffer = ByteArray(65536)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            size += count
                            digest.update(buffer, 0, count)
                        }
                    }
                } catch (error: java.io.IOException) { throw CacheException("cannot read cached bootstrap", cause = error) }
                val actual = digest.digest().joinToString("") { "%02x".format(it) }
                if (size != expectedSize || actual != expected) throw ChecksumException("cached bootstrap checksum mismatch")
            }
            val files = rows.values.map { (name, row) ->
                FileInfo(name, row["url"].optionalText(), (row["size"] as? JsonValue.Integer)?.value, row["sha256"].optionalText())
            }
            Reader.openRemoteBgzf(java.io.File(directory, archiveName), files, historicalOffsetsPolicy,
                commercialOnly, commercialBasis, cache, stamp, archiveUrl, timeout, userAgent, offline, proxy, caFile)
        } else {
            val checksumPath = java.io.File(directory, "OTC_$stamp.sha256")
            val checksums = if (!checksumPath.exists()) null else try {
                checksumPath.readLines(Charsets.UTF_8).filter { it.isNotBlank() }.associate { line ->
                    val match = Regex("""([a-fA-F0-9]{64})[ \t]+\*?(.+)""").matchEntire(line)
                        ?: throw InvalidReleaseException("invalid checksum row")
                    match.groupValues[2].trim() to match.groupValues[1].lowercase()
                }
            } catch (error: java.io.IOException) { throw CacheException("cannot read cached checksum file", cause = error) }
            for (name in listOf("OTC_$stamp.jsonl", "OTC_$stamp.meta.json")) {
                val expected = rows[name]["sha256"].optionalText() ?: throw CacheException("cached file is not verified")
                if (checksums != null) {
                    if (checksums[name] != expected) throw ChecksumException("cached checksum disagrees with receipt")
                } else {
                    val expectedSize = (rows[name]["size"] as? JsonValue.Integer)?.value ?: throw CacheException("invalid cached size")
                    val digest = java.security.MessageDigest.getInstance("SHA-256")
                    var size = 0L
                    try {
                        java.io.File(directory, name).inputStream().use { input ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                val count = input.read(buffer)
                                if (count < 0) break
                                size += count
                                digest.update(buffer, 0, count)
                            }
                        }
                    } catch (error: java.io.IOException) { throw CacheException("cannot read cached file", cause = error) }
                    val actual = digest.digest().joinToString("") { "%02x".format(it) }
                    if (size != expectedSize || !actual.equals(expected, ignoreCase = true)) throw ChecksumException("cached file checksum mismatch")
                }
            }
            val path = java.io.File(directory, "OTC_$stamp.jsonl")
            if (!path.isFile) throw OfflineException("cached release files unavailable")
            val files = rows.values.keys.sorted().map { name ->
                val row = rows[name]
                FileInfo(name, row["url"].optionalText(), row["size"].optionalNumber()?.toLong(),
                    row["sha256"].optionalText()?.lowercase(java.util.Locale.ROOT))
            }
            Reader.openFile(path.path, mode, historicalOffsetsPolicy, commercialOnly, commercialBasis,
                indexPath = java.io.File(directory, "index-v1.json"), fileInfoOverride = files).release
        }
        release.noteVersionDoi(marker["zenodo_version_doi"].optionalText())
        return OpenTideConstants(release, LoadedFrom.CACHE, null, null).also { it.setCacheRoot(cacheDir) }
    }

    private fun downloadEagerGzip(url: String, compressedSize: Long?, compressedHash: String, decodedHash: String,
        destination: java.io.File, timeout: Double, userAgent: String?, proxy: String?, caFile: String?): Long {
        val compressed = java.nio.file.Files.createTempFile(destination.parentFile.toPath(), ".tmp-gzip-", "").toFile()
        try {
            Http.download(url, timeout, userAgent, compressedSize, compressedHash, compressed, proxy, caFile)
            val digest = java.security.MessageDigest.getInstance("SHA-256")
            var size = 0L
            try {
                java.util.zip.GZIPInputStream(compressed.inputStream()).use { input ->
                    java.io.FileOutputStream(destination).use { output ->
                        val buffer = ByteArray(65536)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            size += count
                            digest.update(buffer, 0, count)
                            output.write(buffer, 0, count)
                        }
                        output.fd.sync()
                    }
                }
            } catch (error: java.util.zip.ZipException) {
                throw InvalidReleaseException("invalid gzip", cause = error)
            } catch (error: java.io.EOFException) {
                throw InvalidReleaseException("invalid gzip", cause = error)
            } catch (error: java.io.IOException) {
                throw CacheException("cannot decompress release", cause = error)
            }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            if (actual != decodedHash) throw ChecksumException("decoded checksum mismatch", mapOf("file" to destination.path, "expected" to decodedHash, "actual" to actual))
            return size
        } finally {
            compressed.delete()
        }
    }

    private fun openDirect(stamp: String, baseUrl: String, timeout: Double, userAgent: String?, cacheDir: String?,
        proxy: String?, caFile: String?,
        mode: Mode, historicalOffsetsPolicy: String, commercialOnly: Boolean, commercialBasis: String, verifyOnOpen: Boolean): OpenTideConstants {
        val base = java.net.URI(if (baseUrl.endsWith('/')) baseUrl else "$baseUrl/")
        val manifestName = "OTC_$stamp.sha256"
        val manifestBytes = Http.get(base.resolve(manifestName).toString(), timeout, userAgent, maxBytes = 16 * 1024 * 1024, proxy = proxy, caFile = caFile)
        RemoteBootstrap.requireChecksumRow(manifestBytes)
        val text = try { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(manifestBytes)).toString() }
        catch (error: java.nio.charset.CharacterCodingException) { throw InvalidReleaseException("checksum file not UTF8", cause = error) }
        val rows = linkedMapOf<String, String>()
        for (line in text.lines().filter { it.isNotBlank() }) {
            val match = Regex("""([a-fA-F0-9]{64})[ \t]+\*?(.+)""").matchEntire(line)
                ?: throw InvalidReleaseException("invalid checksum row")
            val name = match.groupValues[2].trim()
            val evidence = Regex("""evidence/sha256/[0-9a-f]{64}\.json""").matches(name)
            if (name.isEmpty() || name in listOf(".", "..") || name.contains(92.toChar()) ||
                ('/' in name && !evidence) || rows.put(name, match.groupValues[1].lowercase()) != null) {
                throw InvalidReleaseException("invalid checksum filename")
            }
        }
        if (rows.isEmpty()) throw NetworkException("checksum body has no checksum row")
        val dataName = "OTC_$stamp.${if (mode == Mode.EAGER) "json" else "jsonl"}"
        val gzipName = "OTC_$stamp.json.gz"
        val metaName = "OTC_$stamp.meta.json"
        val archiveName = "OTC_$stamp.jsonl.gz"
        val bootstrap = listOf("OTC_$stamp.station-index.json.gz", "OTC_$stamp.index-v1.json.gz", "$archiveName.gzi", metaName)
        val bgzf = mode == Mode.STREAM && (bootstrap + archiveName).all { it in rows }
        val required = if (bgzf) bootstrap else if (mode == Mode.EAGER) listOf(dataName) else listOf(dataName, metaName)
        if (required.any { it !in rows }) throw ChecksumException("required file not listed")
        val cache = Cache(ClientOptions.cacheRoot(cacheDir))
        return cache.withReleaseLock(stamp) {
            val directory = cache.releaseDir(stamp)
            val existing = cache.verified(stamp)
            if (existing != null) {
                val existingRows = existing["files"].objectValue()
                if (required.any { name -> existingRows[name]["sha256"].optionalText()?.let { it != rows[name] } == true }) {
                    throw CacheException("cached release differs from checksum file")
                }
                if (required.all { name -> existingRows[name]["sha256"].optionalText() != null && java.io.File(directory, name).isFile }) {
                    try {
                        return@withReleaseLock openCached(cache, stamp, existing, cacheDir, mode, historicalOffsetsPolicy,
                            commercialOnly, commercialBasis, base.resolve(archiveName).toString(), timeout, userAgent, false, proxy, caFile, verifyOnOpen)
                    } catch (_: ChecksumException) {
                        // Preserve this copy until a verified replacement is available.
                    } catch (_: InvalidReleaseException) {
                        // A malformed cached copy follows the same recovery path.
                    }
                }
            }
            val staged = mutableListOf<Pair<java.io.File, java.io.File>>()
            val sizes = linkedMapOf<String, Long>()
            try {
                for (name in required) {
                    val temporary = java.nio.file.Files.createTempFile(directory.toPath(), ".tmp-", "").toFile()
                    staged.add(temporary to java.io.File(directory, name))
                    sizes[name] = if (mode == Mode.EAGER && name == dataName && gzipName in rows) {
                        downloadEagerGzip(base.resolve(gzipName).toString(), null, rows.getValue(gzipName), rows.getValue(dataName),
                            temporary, timeout, userAgent, proxy, caFile)
                    } else Http.download(base.resolve(name).toString(), timeout, userAgent, null, rows.getValue(name), temporary, proxy, caFile)
                }
                if (existing != null) {
                    try {
                        val backup = java.nio.file.Files.createTempDirectory(directory.toPath(), ".recovery-")
                        for (name in required + listOf(manifestName, ".verified")) {
                            val source = java.io.File(directory, name).toPath()
                            if (java.nio.file.Files.exists(source)) java.nio.file.Files.copy(source, backup.resolve(name))
                        }
                    } catch (error: java.io.IOException) {
                        throw CacheException("cannot preserve cached release", cause = error)
                    }
                }
                for ((temporary, destination) in staged) cache.atomicPublish(temporary, destination)
                cache.atomicWrite(java.io.File(directory, manifestName), manifestBytes)
                val listed = rows.map { (name, hash) -> FileInfo(name, base.resolve(name).toString(), sizes[name], hash) }
                val selectedFiles = linkedMapOf<String, FileInfo>()
                for ((name, row) in (existing?.get("files") as? JsonValue.Object)?.values.orEmpty()) {
                    if (name != manifestName && row["sha256"].optionalText() != null && java.io.File(directory, name).isFile) {
                        selectedFiles[name] = FileInfo(name, row["url"].optionalText(), row["size"].optionalNumber()?.toLong(), row["sha256"].optionalText())
                    }
                }
                for (name in required) selectedFiles[name] = FileInfo(name, base.resolve(name).toString(), sizes.getValue(name), rows.getValue(name))
                val opened = if (bgzf) {
                    val release = Reader.openRemoteBgzf(java.io.File(directory, archiveName), listed, historicalOffsetsPolicy,
                        commercialOnly, commercialBasis, cache, stamp, base.resolve(archiveName).toString(), timeout, userAgent, false, proxy, caFile)
                    OpenTideConstants(release, LoadedFrom.DOWNLOAD, null, null)
                } else Reader.openFile(java.io.File(directory, dataName).path, mode, historicalOffsetsPolicy, commercialOnly, commercialBasis,
                    indexPath = java.io.File(directory, "index-v1.json"), fileInfoOverride = selectedFiles.toSortedMap().values.toList())
                try {
                    val files = linkedMapOf<String, JsonValue>()
                    for (name in required) files[name] = JsonValue.Object(mapOf(
                        "sha256" to JsonValue.Text(rows.getValue(name)), "size" to JsonValue.Integer(sizes.getValue(name)),
                        "url" to JsonValue.Text(base.resolve(name).toString())))
                    val verified = receipt(stamp, directory, existing, files, opened.release, null)
                    opened.release.noteVersionDoi(verified["zenodo_version_doi"].optionalText())
                    cache.atomicWrite(java.io.File(directory, ".verified"), CacheJson.encode(verified))
                    OpenTideConstants(opened.release, LoadedFrom.DOWNLOAD, null, null).also { it.setCacheRoot(cacheDir) }
                } catch (error: Throwable) {
                    opened.close()
                    throw error
                }
            } finally {
                for ((temporary, _) in staged) temporary.delete()
            }
        }
    }

    suspend fun openRemoteJsonl(selected: String, policy: OnNetworkError, baseUrl: String, timeout: Double, userAgent: String?, cacheDir: String?,
        mode: Mode, historicalOffsetsPolicy: String, commercialOnly: Boolean, commercialBasis: String, context: CatalogContext,
        resolvedTarget: RemoteBootstrap.Target? = null): OpenTideConstants = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        if (selected != "latest" && Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?").matches(selected)) {
            val cache = Cache(ClientOptions.cacheRoot(cacheDir))
            if (cache.verified(selected) != null) {
                val cached = try {
                    cache.withReleaseLock(selected) {
                        val marker = cache.verified(selected) ?: return@withReleaseLock null
                        val entries = marker["files"].objectValue()
                        val cacheDirectory = cache.releaseDir(selected)
                        fun present(name: String) = entries[name]["sha256"].optionalText() != null && java.io.File(cacheDirectory, name).isFile
                        val ordinary = if (mode == Mode.EAGER) listOf("OTC_$selected.json")
                            else listOf("OTC_$selected.jsonl", "OTC_$selected.meta.json")
                        val compressed = listOf("OTC_$selected.station-index.json.gz", "OTC_$selected.index-v1.json.gz",
                            "OTC_$selected.jsonl.gz.gzi", "OTC_$selected.meta.json")
                        if (!ordinary.all(::present) && (mode != Mode.STREAM || !compressed.all(::present))) return@withReleaseLock null
                        val archive = "OTC_$selected.jsonl.gz"
                        val url = marker["files"][archive]["url"].optionalText() ?: "${baseUrl.trimEnd('/')}/$archive"
                        openCached(cache, selected, marker, cacheDir, mode, historicalOffsetsPolicy,
                            commercialOnly, commercialBasis, url, timeout, userAgent, false, context.proxy, context.caFile, context.verifyOnOpen)
                    }
                } catch (_: ChecksumException) { null }
                  catch (_: InvalidReleaseException) { null }
                  catch (_: OfflineException) { null }
                if (cached != null) return@withContext cached.also {
                    it.catalogContext = context
                    it.configureUpdate(mode, true)
                    it.configureAutoUpdate(context.autoUpdate, context.updateInterval, context.logger)
                }
            }
        }
        try {
            if (selected != "latest") {
                if (!Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?").matches(selected)) throw InvalidArgumentException("invalid datestamp")
                return@withContext openDirect(selected, baseUrl, timeout, userAgent, cacheDir, context.proxy, context.caFile,
                    mode, historicalOffsetsPolicy, commercialOnly, commercialBasis, context.verifyOnOpen).also {
                    it.catalogContext = context
                    it.configureUpdate(mode, true)
                    it.configureAutoUpdate(context.autoUpdate, context.updateInterval, context.logger)
                }
            }
            val cache = Cache(ClientOptions.cacheRoot(cacheDir))
            val target = resolvedTarget ?: CatalogOperations.latestTarget(cache, context)
            val stamp = target.datestamp
            val dataName = "OTC_$stamp.${if (mode == Mode.EAGER) "json" else "jsonl"}"
            val gzipName = "OTC_$stamp.json.gz"
            val metaName = "OTC_$stamp.meta.json"
            val archiveName = "OTC_$stamp.jsonl.gz"
            if (selected == "latest" && cache.verified(stamp) != null) {
                val cached = try {
                    cache.withReleaseLock(stamp) {
                        val marker = cache.verified(stamp) ?: return@withReleaseLock null
                        val entries = marker["files"].objectValue().values
                        if (entries.isEmpty() || entries.any { (name, row) ->
                                val source = target.files[name]
                                source == null || row["sha256"].optionalText() != source.sha256 ||
                                    (row["size"] as? JsonValue.Integer)?.value != source.size
                            }) return@withReleaseLock null
                        val directory = cache.releaseDir(stamp)
                        val ordinary = if (mode == Mode.EAGER) listOf("OTC_$stamp.json") else listOf(dataName, metaName)
                        val compressed = listOf("OTC_$stamp.station-index.json.gz", "OTC_$stamp.index-v1.json.gz", "$archiveName.gzi", metaName)
                        fun present(name: String) = entries[name]?.get("sha256")?.optionalText() != null && java.io.File(directory, name).isFile
                        if (!ordinary.all(::present) && (mode != Mode.STREAM || !compressed.all(::present))) return@withReleaseLock null
                        val manifestFile = java.io.File(cache.releaseDir(stamp), "OTC_$stamp.sha256")
                        val listed = target.files[manifestFile.name] ?: return@withReleaseLock null
                        if (!manifestFile.isFile || manifestFile.length() != listed.size) return@withReleaseLock null
                        val digest = java.security.MessageDigest.getInstance("SHA-256")
                        manifestFile.inputStream().use { input ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                val count = input.read(buffer)
                                if (count < 0) break
                                digest.update(buffer, 0, count)
                            }
                        }
                        if (digest.digest().joinToString("") { "%02x".format(it) } != listed.sha256) return@withReleaseLock null
                        val current = notePointerDoi(cache, stamp, marker, target.raw["zenodo_version_doi"].optionalText())
                        openCached(cache, stamp, current, cacheDir, mode, historicalOffsetsPolicy, commercialOnly,
                            commercialBasis, target.files[archiveName]?.url?.toString() ?: "", timeout, userAgent,
                            false, context.proxy, context.caFile, context.verifyOnOpen)
                    }
                } catch (_: ChecksumException) { null }
                  catch (_: InvalidReleaseException) { null }
                  catch (_: OfflineException) { null }
                if (cached != null) return@withContext cached.also {
                    it.catalogContext = context
                    it.configureUpdate(mode, false)
                    it.configureAutoUpdate(context.autoUpdate, context.updateInterval, context.logger)
                }
            }
            val manifest = RemoteBootstrap.manifest(target, timeout, userAgent, context.proxy, context.caFile)
            val bootstrap = listOf("OTC_$stamp.station-index.json.gz", "OTC_$stamp.index-v1.json.gz",
                "$archiveName.gzi", metaName)
            val bgzf = mode == Mode.STREAM && (bootstrap + archiveName).all { it in manifest.rows }
            val required = if (bgzf) bootstrap else if (mode == Mode.EAGER) listOf(dataName) else listOf(dataName, metaName)
            cache.withReleaseLock(stamp) {
                val directory = cache.releaseDir(stamp)
                val existing = cache.verified(stamp)
                if (existing != null) {
                    val existingRows = existing["files"].objectValue()
                    if (required.any { name -> existingRows[name]["sha256"].optionalText()?.let { it != target.files[name]?.sha256 } == true }) {
                        throw CacheException("cached release differs from pointer")
                    }
                    val archiveUrl = target.files[archiveName]?.url?.toString() ?: ""
                    if (required.all { name -> existingRows[name]["sha256"].optionalText() != null && java.io.File(directory, name).isFile }) {
                        try {
                            val current = notePointerDoi(cache, stamp, existing, target.raw["zenodo_version_doi"].optionalText())
                            return@withReleaseLock openCached(cache, stamp, current, cacheDir, mode, historicalOffsetsPolicy,
                                commercialOnly, commercialBasis, archiveUrl, timeout, userAgent, false, context.proxy, context.caFile, context.verifyOnOpen)
                        } catch (_: ChecksumException) {
                            // Keep the old copy until a complete replacement has been verified.
                        } catch (_: InvalidReleaseException) {
                            // A malformed cached copy follows the same recovery path.
                        }
                    }
                }
                val staged = mutableListOf<Pair<java.io.File, java.io.File>>()
                try {
                    for (name in required) {
                        val row = target.files[name] ?: throw ChecksumException("required file not listed", mapOf("file" to name))
                        if (manifest.rows[name] != row.sha256) throw ChecksumException("pointer/checksum disagreement", mapOf("file" to name))
                        val temp = java.nio.file.Files.createTempFile(directory.toPath(), ".tmp-", "").toFile()
                        staged.add(temp to java.io.File(directory, name))
                        if (mode == Mode.EAGER && name == dataName && gzipName in manifest.rows) {
                            val compressed = target.files[gzipName] ?: throw ChecksumException("required file not listed", mapOf("file" to gzipName))
                            if (manifest.rows[gzipName] != compressed.sha256) throw ChecksumException("pointer/checksum disagreement", mapOf("file" to gzipName))
                            val decodedSize = downloadEagerGzip(compressed.url.toString(), compressed.size, compressed.sha256, row.sha256,
                                temp, timeout, userAgent, context.proxy, context.caFile)
                            if (decodedSize != row.size) throw ChecksumException("decoded size mismatch", mapOf("file" to dataName))
                        } else Http.download(row.url.toString(), timeout, userAgent, row.size, row.sha256, temp, context.proxy, context.caFile)
                    }
                    if (existing != null) {
                        try {
                            val backup = java.nio.file.Files.createTempDirectory(directory.toPath(), ".recovery-")
                            for (name in required + listOf("OTC_$stamp.sha256", ".verified")) {
                                val source = java.io.File(directory, name).toPath()
                                if (java.nio.file.Files.exists(source)) java.nio.file.Files.copy(source, backup.resolve(name))
                            }
                        } catch (error: java.io.IOException) {
                            throw CacheException("cannot preserve cached release", cause = error)
                        }
                    }
                    for ((temporary, destination) in staged) cache.atomicPublish(temporary, destination)
                    cache.atomicWrite(java.io.File(directory, "OTC_$stamp.sha256"), manifest.bytes)
                    val listedFiles = target.files.values.map { FileInfo(it.name, it.url.toString(), it.size, it.sha256) }
                    val opened = if (bgzf) {
                        val archive = target.files[archiveName] ?: throw ChecksumException("archive not listed")
                        val release = Reader.openRemoteBgzf(java.io.File(directory, archiveName), listedFiles,
                            historicalOffsetsPolicy, commercialOnly, commercialBasis, cache, stamp,
                            archive.url.toString(), timeout, userAgent, false, context.proxy, context.caFile)
                        OpenTideConstants(release, LoadedFrom.DOWNLOAD, null, null)
                    } else Reader.openFile(java.io.File(directory, dataName).path, mode,
                        historicalOffsetsPolicy, commercialOnly, commercialBasis, indexPath = java.io.File(directory, "index-v1.json"),
                        fileInfoOverride = listedFiles)
                    try {
                        val files = linkedMapOf<String, JsonValue>()
                        for (name in required) {
                            val row = target.files.getValue(name)
                            files[name] = JsonValue.Object(mapOf("sha256" to JsonValue.Text(row.sha256),
                                "size" to JsonValue.Integer(row.size), "url" to JsonValue.Text(row.url.toString())))
                        }
                        val verified = receipt(stamp, directory, existing, files, opened.release, target.raw["zenodo_version_doi"].optionalText())
                        opened.release.noteVersionDoi(verified["zenodo_version_doi"].optionalText())
                        cache.atomicWrite(java.io.File(directory, ".verified"), CacheJson.encode(verified))
                        OpenTideConstants(opened.release, LoadedFrom.DOWNLOAD, null, null).also { it.setCacheRoot(cacheDir) }
                    } catch (error: Throwable) {
                        opened.close()
                        throw error
                    }
                } finally {
                    for ((temporary, _) in staged) temporary.delete()
                }
            }.also { it.catalogContext = context; it.configureUpdate(mode, selected != "latest"); it.configureAutoUpdate(context.autoUpdate, context.updateInterval, context.logger) }
        } catch (error: NetworkException) {
            val cache = Cache(ClientOptions.cacheRoot(cacheDir))
            for (stamp in RemoteBootstrap.fallbackCandidates(cache, selected, policy, error)) {
                val marker = cache.verified(stamp) ?: continue
                try {
                    val opened = openCached(cache, stamp, marker, cacheDir, mode, historicalOffsetsPolicy,
                        commercialOnly, commercialBasis, "", timeout, userAgent, true, verifyOnOpen = context.verifyOnOpen)
                    return@withContext OpenTideConstants(opened.release, LoadedFrom.CACHE_AFTER_ERROR, error, null)
                        .also { it.setCacheRoot(cacheDir); it.catalogContext = context; it.configureUpdate(mode, selected != "latest"); it.configureAutoUpdate(context.autoUpdate, context.updateInterval, context.logger) }
                } catch (_: OpenTideConstantsException) {
                    // An unusable candidate is left intact; try the next verified release.
                }
            }
            throw error
        }
    }

}

internal data class CatalogContext(val baseUrl: String, val timeout: Double, val userAgent: String?,
    val offline: Boolean, val policy: OnNetworkError, val proxy: String? = null, val caFile: String? = null,
    val autoUpdate: Boolean = false, val updateInterval: Double = 86400.0, val logger: ((String) -> Unit)? = null,
    val verifyOnOpen: Boolean = false)

internal object CatalogOperations {
    suspend fun releases(cache: Cache, context: CatalogContext): List<ReleaseInfo> =
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            if (context.offline) return@withContext CachedCatalog.releases(cache, context.baseUrl)
            try {
                val values = fetch(cache, context, "OTC_index.json") ?: throw ReleaseNotFoundException("release index missing")
                immutableList(values.map(::materialize))
            } catch (error: NetworkException) {
                if (context.policy != OnNetworkError.USE_CACHE) throw error
                try { CachedCatalog.releases(cache, context.baseUrl) } catch (_: OfflineException) { throw error }
            }
        }

    suspend fun latest(cache: Cache, context: CatalogContext): ReleaseInfo =
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { materialize(latestTarget(cache, context)) }

    fun latestTarget(cache: Cache, context: CatalogContext): RemoteBootstrap.Target {
            if (context.offline) throw OfflineException("offline: latest pointer is unavailable")
            var target: RemoteBootstrap.Target? = null
            for (name in listOf("OTC_latest-f1.json", "OTC_latest.json")) {
                val values = fetch(cache, context, name)
                if (values != null) { target = values.single(); break }
            }
            val selected = target ?: throw ReleaseNotFoundException("latest pointer missing")
            if (readable(selected)) return selected
            val alternatives = fetch(cache, context, "OTC_index.json") ?: emptyList()
            alternatives.firstOrNull(::readable)?.let { return it }
            val tooNew = (listOf(selected) + alternatives).firstOrNull { it.formatVersion.substringBefore('.') == "1" }
            if (tooNew != null) {
                throw RemoteBootstrap.readerTooOld(tooNew)
            }
            throw UnsupportedFormatException("unsupported pointer format")
        }

    suspend fun newerMajor(cache: Cache, context: CatalogContext): Long? =
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val pointer = fetch(cache, context, "OTC_latest.json")?.singleOrNull() ?: return@withContext null
            val major = pointer.formatVersion.substringBefore('.').toLongOrNull() ?: return@withContext null
            if (major > 1) major else null
        }

    private fun readable(target: RemoteBootstrap.Target): Boolean {
        val version = target.minReaderVersion.split('.').map { it.toBigInteger() }
        return target.formatVersion.substringBefore('.') == "1" &&
            (version[0] < java.math.BigInteger.ONE || version[0] == java.math.BigInteger.ONE && version[1] == java.math.BigInteger.ZERO)
    }

    private fun fetch(cache: Cache, context: CatalogContext, name: String): List<RemoteBootstrap.Target>? {
        val base = java.net.URI(if (context.baseUrl.endsWith('/')) context.baseUrl else "${context.baseUrl}/")
        val url = base.resolve(name).toURL()
        fun parse(bytes: ByteArray): List<RemoteBootstrap.Target> = if (name == "OTC_index.json") {
            RemoteBootstrap.parseCatalog(bytes, url)
        } else listOf(RemoteBootstrap.parsePointer(bytes, url))
        val stored = cache.readPointer(name)
        val cached = stored?.let { try { parse(it.bytes) } catch (_: OpenTideConstantsException) { null } }
        val etag = if (cached != null) stored?.etag else null
        val response = Http.response(url.toString(), context.timeout, context.userAgent, etag, maxBytes = 16 * 1024 * 1024, proxy = context.proxy, caFile = context.caFile)
        if (response.status == 404) return null
        if (response.status == 304) {
            if (etag == null) throw NetworkException("HTTP 304 without If-None-Match", mapOf("status" to 304))
            return cached
        }
        if (response.status != 200) throw NetworkException("HTTP ${response.status}", mapOf("status" to response.status))
        val parsed = parse(response.bytes)
        try { CachedCatalog.store(cache, name, response.bytes, response.etag, context.baseUrl) }
        catch (_: CacheException) { /* A cache write failure does not invalidate the live response. */ }
        return parsed
    }

    internal fun materialize(target: RemoteBootstrap.Target): ReleaseInfo {
        val raw = target.raw
        val files = target.files.values.sortedWith(Comparator { left, right -> left.name.compareTo(right.name) }).map { row ->
            FileInfo(row.name, row.url.toString(), row.size, row.sha256)
        }
        return ReleaseInfo(target.datestamp, target.formatVersion, raw["concept_doi"].optionalText(),
            raw["zenodo_version_doi"].optionalText(), raw["content_sha256"].optionalText() ?: "", immutableList(files))
    }
}

internal object DownloadOperations {
    suspend fun run(cache: Cache, context: CatalogContext, selected: String, destination: String,
        formats: List<Format>, overwrite: Boolean): List<String> = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        if (selected != "latest" && !Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?").matches(selected) ||
            destination.isEmpty() || formats.isEmpty() || Format.OTHER in formats) throw InvalidArgumentException("invalid download option")
        var target: RemoteBootstrap.Target? = null
        val stamp = if (selected != "latest") selected else if (context.offline) {
            cache.cachedReleases().firstOrNull() ?: throw OfflineException("no cached release")
        } else {
            try {
                target = RemoteBootstrap.latest(context.baseUrl, context.timeout, context.userAgent, context.proxy, context.caFile)
                target.datestamp
            } catch (error: NetworkException) {
                if (context.policy != OnNetworkError.USE_CACHE) throw error
                cache.cachedReleases().firstOrNull() ?: throw error
            }
        }
        val marker = cache.verified(stamp)
        val name = "OTC_$stamp.sha256"
        val path = java.io.File(cache.releaseDir(stamp), name)
        var bytes: ByteArray? = null
        var rows: Map<String, String>? = null
        if (marker != null && path.isFile) {
            try {
                val cached = path.readBytes()
                val parsed = parseManifest(cached)
                bind(target, name, cached, parsed)
                val marked = marker["files"].objectValue()
                if (marked.values.any { (file, entry) -> parsed[file] != entry["sha256"].optionalText() }) {
                    throw ChecksumException("cached checksum disagrees with receipt")
                }
                bytes = cached
                rows = parsed
            } catch (error: OpenTideConstantsException) {
                if (context.offline) throw error
            } catch (error: java.io.IOException) {
                if (context.offline) throw CacheException("cannot read cached checksum file", cause = error)
            }
        }
        if (bytes == null || rows == null) {
            if (context.offline) throw OfflineException("checksum is not cached")
            val base = java.net.URI(if (context.baseUrl.endsWith('/')) context.baseUrl else "${context.baseUrl}/")
            val pointer = target?.files?.get(name)
            val url = pointer?.url?.toString() ?: base.resolve(name).toString()
            bytes = Http.get(url, context.timeout, context.userAgent, listed = pointer != null,
                maxBytes = 16 * 1024 * 1024, proxy = context.proxy, caFile = context.caFile)
            RemoteBootstrap.requireChecksumRow(bytes)
            rows = parseManifest(bytes)
            bind(target, name, bytes, rows)
        }
        val resolvedRows = rows
        val base = java.net.URI(if (context.baseUrl.endsWith('/')) context.baseUrl else "${context.baseUrl}/")
        val files = resolvedRows.mapValues { (file, hash) ->
            val row = target?.files?.get(file)
            FileInfo(file, row?.url?.toString() ?: base.resolve(file).toString(), row?.size, hash)
        }
        Download.runSource(cache, Download.Source(stamp, resolvedRows, bytes, files), java.io.File(destination),
            formats, overwrite, context.timeout, context.userAgent, context.offline, context.proxy, context.caFile)
    }

    private fun bind(target: RemoteBootstrap.Target?, manifestName: String, bytes: ByteArray, rows: Map<String, String>) {
        if (target == null) return
        val pointer = target.files[manifestName]
        if (pointer != null) {
            val hash = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
            if (hash != pointer.sha256 || bytes.size.toLong() != pointer.size) throw ChecksumException("checksum file differs from pointer")
        }
        val expected = target.files.filterKeys { it != manifestName }
        if (expected.isNotEmpty() && (rows.keys != expected.keys || expected.any { (name, row) -> rows[name] != row.sha256 })) {
            throw ChecksumException("pointer/checksum disagreement")
        }
    }

    private fun parseManifest(bytes: ByteArray): Map<String, String> {
        val text = try { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString() }
        catch (error: java.nio.charset.CharacterCodingException) { throw InvalidReleaseException("checksum file not UTF8", cause = error) }
        val rows = linkedMapOf<String, String>()
        for (line in text.lines().filter { it.isNotBlank() }) {
            val parts = line.split(Regex("[ \\t]+"), limit = 2)
            if (parts.size != 2) throw InvalidReleaseException("invalid checksum row")
            val hash = parts[0]
            val name = parts[1].trim().trim('*')
            val evidence = Regex("evidence/sha256/[0-9a-f]{64}\\.json").matches(name)
            if (!Regex("[a-fA-F0-9]{64}").matches(hash) || name.isEmpty() || name == "." || name == ".." ||
                '\\' in name || '\u0000' in name || Regex("^[A-Za-z]:").containsMatchIn(name) || ('/' in name && !evidence) || name in rows) {
                throw InvalidReleaseException("invalid checksum row")
            }
            rows[name] = hash.lowercase()
        }
        if (rows.isEmpty()) throw InvalidReleaseException("empty checksum file")
        return immutableMap(rows)
    }
}
