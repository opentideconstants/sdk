// Generated from conformance/api.json.
@file:Suppress("UNUSED_PARAMETER")

package org.opentideconstants

import java.time.Instant
import java.time.ZonedDateTime

class OpenTideConstants internal constructor(
    val release: Release,
    val loadedFrom: LoadedFrom,
    val lastError: OpenTideConstantsException?,
    val newerFormatMajor: Long?
) : AutoCloseable {
    suspend fun releases(): List<ReleaseInfo> = throw UnsupportedOperationException("SDK operation is not implemented")

    suspend fun latest(): ReleaseInfo = throw UnsupportedOperationException("SDK operation is not implemented")

    suspend fun checkForUpdate(): ReleaseInfo? = throw UnsupportedOperationException("SDK operation is not implemented")

    suspend fun update(): UpdateResult = throw UnsupportedOperationException("SDK operation is not implemented")

    suspend fun download(release: String = "latest", to: String, formats: List<Format> = listOf(Format.JSONL), overwrite: Boolean = false): List<String> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun verify(): Boolean = throw UnsupportedOperationException("SDK operation is not implemented")

    fun cachedReleases(): List<String> = throw UnsupportedOperationException("SDK operation is not implemented")

    suspend fun prune(keep: Long = 3): List<String> = throw UnsupportedOperationException("SDK operation is not implemented")

    override fun close(): Unit = release.close()

    fun station(stationId: String): Station? = release.station(stationId = stationId)

    fun requireStation(stationId: String): Station = release.requireStation(stationId = stationId)

    fun tombstone(stationId: String): Tombstone? = release.tombstone(stationId = stationId)

    fun stationByAlias(system: String, aliasId: String): Station? = release.stationByAlias(system = system, aliasId = aliasId)

    fun stations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = release.stations(country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun iterStations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Iterator<Station> = release.iterStations(country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun search(name: String, limit: Long? = null, match: String? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = release.search(name = name, limit = limit, match = match, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun bbox(south: Double, west: Double, north: Double, east: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = release.bbox(south = south, west = west, north = north, east = east, limit = limit, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun near(lat: Double, lon: Double, radiusKm: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Nearby> = release.near(lat = lat, lon = lon, radiusKm = radiusKm, limit = limit, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun nearest(lat: Double, lon: Double, maxKm: Double? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Nearby? = release.nearest(lat = lat, lon = lon, maxKm = maxKm, country = country, type = type, kind = kind, source = source, sourceType = sourceType, includeFlagged = includeFlagged, includeFallback = includeFallback)

    fun referenceStation(station: Station): Station? = release.referenceStation(station = station)

    fun subordinatesOf(station: Station): List<Station> = release.subordinatesOf(station = station)

    fun attribution(stations: List<Station>? = null): String = release.attribution(stations = stations)

    fun heights(station: Station, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = release.heights(station = station, start = start, stop = stop, stepS = stepS, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun heights(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = release.heights(stationId = stationId, start = start, stop = stop, stepS = stepS, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun heightsAt(station: Station, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = release.heightsAt(station = station, times = times, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun heightsAt(stationId: String, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = release.heightsAt(stationId = stationId, times = times, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun extremes(station: Station, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList = release.extremes(station = station, start = start, stop = stop, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun extremes(stationId: String, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList = release.extremes(stationId = stationId, start = start, stop = stop, datum = datum, setId = setId, offsetId = offsetId, units = units, profile = profile)

    fun currents(station: Station, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries = release.currents(station = station, start = start, stop = stop, stepS = stepS, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun currents(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries = release.currents(stationId = stationId, start = start, stop = stop, stepS = stepS, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun currentEvents(station: Station, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList = release.currentEvents(station = station, start = start, stop = stop, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun currentEvents(stationId: String, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList = release.currentEvents(stationId = stationId, start = start, stop = stop, binNumber = binNumber, setId = setId, units = units, profile = profile)

    fun datums(station: Station, setId: String? = null, allSets: Boolean = false): DatumsResult = release.datums(station = station, setId = setId, allSets = allSets)

    fun datums(stationId: String, setId: String? = null, allSets: Boolean = false): DatumsResult = release.datums(stationId = stationId, setId = setId, allSets = allSets)

    fun ranges(station: Station, setId: String? = null): Ranges = release.ranges(station = station, setId = setId)

    fun ranges(stationId: String, setId: String? = null): Ranges = release.ranges(stationId = stationId, setId = setId)

    fun astroTable(id: String? = null): AstroTable? = release.astroTable(id = id)

    fun datumSources(station: Station, setId: String? = null): DatumSources = release.datumSources(station = station, setId = setId)

    fun datumSources(stationId: String, setId: String? = null): DatumSources = release.datumSources(stationId = stationId, setId = setId)

    companion object {
        suspend fun open(release: String? = null, file: String? = null, cacheDir: String? = null, offline: Boolean? = null, mode: Mode = Mode.STREAM, baseUrl: String? = null, timeout: Double? = null, proxy: String? = null, caFile: String? = null, userAgent: String? = null, onNetworkError: OnNetworkError? = null, autoUpdate: Boolean = false, updateInterval: Double = 86400.0, logger: ((String) -> Unit)? = null, verifyOnOpen: Boolean = false, commercialOnly: Boolean = false, commercialBasis: String = "strict", historicalOffsetsPolicy: String = "fallback"): OpenTideConstants {
            if (mode == Mode.OTHER || commercialBasis !in listOf("strict", "as_published_upstream") ||
                historicalOffsetsPolicy !in listOf("fallback", "exclude") ||
                (timeout != null && (!timeout.isFinite() || timeout !in 0.001..1e6)) ||
                !updateInterval.isFinite() || updateInterval <= 0 || onNetworkError == OnNetworkError.OTHER) {
                throw InvalidArgumentException("invalid option")
            }
            if (file == null) throw UnsupportedOperationException("Remote and cache open are not implemented")
            if ((release != null && release != "latest") || offline == true ||
                (onNetworkError != null && onNetworkError != OnNetworkError.USE_CACHE)) {
                throw InvalidArgumentException("file with release/offline/on_network_error")
            }
            if (autoUpdate ||
                baseUrl != null || proxy != null || caFile != null || userAgent != null) {
                throw UnsupportedOperationException("Additional client options are not implemented")
            }
            return Reader.openFile(file, mode, historicalOffsetsPolicy, commercialOnly, commercialBasis)
        }
    }
}
