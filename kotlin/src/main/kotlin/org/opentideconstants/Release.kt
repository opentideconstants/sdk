// Generated from conformance/api.json.
@file:Suppress("UNUSED_PARAMETER")

package org.opentideconstants

import java.io.File
import java.time.Instant
import java.time.ZonedDateTime

class Release internal constructor(
    val datestamp: String,
    created: Instant?,
    val formatVersion: String,
    zenodoVersionDoi: String?,
    val conceptDoi: String?,
    val sourceVersions: Map<String, String>,
    val buildCommit: String?,
    val changelogUrl: String?,
    val files: List<FileInfo>,
    conventions: List<Convention>,
    licences: List<Licence>,
    constituentNames: List<String>,
    stats: Stats?,
    stationCount: Int,
    tombstoneCount: Int,
    citation: String,
    val historicalOffsetsPolicy: String,
    internal val commercialOnly: Boolean = false,
    internal val commercialBasis: String = "strict",
    internal val document: JsonValue.Object = JsonValue.Object(emptyMap()),
    internal val documents: Map<String, JsonValue.Object> = emptyMap(),
    internal val stationSource: StationSource? = null,
    internal val stationEntries: List<IndexEntry> = emptyList()
) {
    @Volatile
    private var storedVersionDoi = zenodoVersionDoi
    val zenodoVersionDoi: String? get() = storedVersionDoi
    private val originalCitation = citation
    val citation: String
        get() {
            if (storedVersionDoi == zenodoVersionDoiAtOpen) return originalCitation
            val link = conceptDoi?.takeIf { it.isNotEmpty() }?.let { "https://doi.org/$it" }
                ?: "https://data.opentideconstants.org/OTC_$datestamp.json"
            val version = storedVersionDoi?.takeIf { it.isNotEmpty() }?.let { " (version DOI: https://doi.org/$it)" } ?: ""
            return "OpenTideConstants contributors (${datestamp.take(4)}). OpenTideConstants, release $datestamp [Data set]. $link$version"
        }
    private val zenodoVersionDoiAtOpen = zenodoVersionDoi
    internal fun noteVersionDoi(doi: String?) { if (doi != null) storedVersionDoi = doi }
    internal var openedFiles: List<File> = emptyList()

    @Volatile
    private var closed = false
    internal fun checkOpen() {
        if (closed) throw FileException("the release is closed")
    }

    internal fun close() {
        closed = true
        stationSource?.close()
    }

    internal fun stationDocument(id: String): JsonValue? {
        checkOpen()
        return documents[id] ?: stationSource?.read(id)?.nullable()
    }

    private val storedConventions = immutableList(conventions)
    private val storedLicences = immutableList(licences)
    private val storedConstituentNames = immutableList(constituentNames)
    private val storedStats = stats
    private val origin = Any()
    private val storedStationCount = stationCount
    private val storedTombstoneCount = tombstoneCount
    val conventions: List<Convention>
        get() {
            checkOpen()
            return storedConventions
        }
    val licences: List<Licence>
        get() {
            checkOpen()
            return storedLicences
        }
    val constituentNames: List<String>
        get() {
            checkOpen()
            return storedConstituentNames
        }
    val stats: Stats
        get() {
            checkOpen()
            return storedStats ?: calculateStats()
        }
    val stationCount: Int
        get() {
            checkOpen()
            return storedStationCount
        }
    val tombstoneCount: Int
        get() {
            checkOpen()
            return storedTombstoneCount
        }

    val created: Instant? = created?.let { Instant.ofEpochSecond(it.epochSecond) }
    fun convention(conventionId: String): Convention? { checkOpen(); return storedConventions.firstOrNull { it.conventionId == conventionId } }

    fun licence(licenceId: String): Licence? { checkOpen(); return storedLicences.firstOrNull { it.licenceId == licenceId } }

    private val orderedEntries = stationEntries.sortedWith(Comparator { left, right -> left.id.compareTo(right.id) })
    private val entriesById = orderedEntries.associateBy { it.id }
    private fun calculateStats(): Stats {
        val types = mutableMapOf<String, Long>()
        val kinds = mutableMapOf<String, Long>()
        val countries = mutableMapOf<String, Long>()
        val sources = mutableMapOf<String, Long>()
        val quality = mutableMapOf<String, Long>()
        fun add(map: MutableMap<String, Long>, key: String) { map[key] = (map[key] ?: 0) + 1 }
        for (entry in orderedEntries) {
            if (entry.status != "active") continue
            val rawType = entry.summary["type"].optionalText()
            add(types, (StationType.entries.firstOrNull { it.value == rawType } ?: StationType.OTHER).value)
            entry.summary["kind"].optionalText()?.let { add(kinds, it) }
            entry.summary["country"].optionalText()?.let { add(countries, it) }
            for (set in entry.sets) {
                val rawStatus = set["qc_status"].optionalText()
                val status = (QcStatus.entries.firstOrNull { it.value == rawStatus } ?: QcStatus.OTHER).value
                add(quality, status)
                if (status == "ok" || status == "flagged") set["source"].optionalText()?.let { add(sources, it) }
            }
        }
        return Stats(immutableMap(types), immutableMap(kinds), immutableMap(countries), immutableMap(sources), immutableMap(quality))
    }
    private val discoveryEligibility by lazy {
        DiscoveryEligibility(orderedEntries, storedLicences.associateBy { it.licenceId },
            storedConventions.associateBy { it.conventionId }, historicalOffsetsPolicy, commercialOnly, commercialBasis,
            stationSource == null || (stationSource as? StationIndex)?.rebuilt == true, ::stationDocument)
    }

    private fun eligible(country: String?, type: String?, kind: String?, source: String?, sourceType: String?,
        includeFlagged: Boolean, includeFallback: Boolean): (IndexEntry) -> Boolean = { entry ->
        discoveryEligibility.eligible(entry, country, type, kind, source, sourceType, includeFlagged, includeFallback)
    }

    fun station(stationId: String): Station? {
        checkOpen()
        val entry = entriesById[stationId] ?: return null
        if (entry.status != "active") return null
        val row = stationDocument(stationId)?.objectValue() ?: throw InvalidReleaseException("station data missing")
        val kind = Kind.entries.firstOrNull { it.value == entry.summary["kind"].optionalText() }
        return StationMaterializer.materialize(row, storedConventions, storedLicences, kind, discoveryEligibility.recommended(entry)).also { it.releaseOrigin = origin }
    }

    fun requireStation(stationId: String): Station = station(stationId) ?: run {
        val removed = tombstone(stationId)
        if (removed != null) throw StationRemovedException("station removed", mapOf("tombstone" to removed.raw))
        throw StationNotFoundException("no station $stationId")
    }

    fun tombstone(stationId: String): Tombstone? {
        checkOpen()
        if (entriesById[stationId]?.status != "removed") return null
        val row = stationDocument(stationId)?.objectValue() ?: throw InvalidReleaseException("station data missing")
        return Tombstone(stationId, row["name"].optionalText(), StationStatus.REMOVED,
            row["removed_in"].requiredText(), RemovedReason.entries.firstOrNull { it.value == row["removed_reason"].optionalText() } ?: RemovedReason.OTHER,
            row["merged_into"].requiredText(), row["detail"].optionalText(), row)
    }

    fun stationByAlias(system: String, aliasId: String): Station? {
        checkOpen()
        return Discovery.alias(orderedEntries, system, aliasId)?.let { station(it.id) }
    }

    fun stations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return immutableList(orderedEntries.filter(permitted).map { requireStation(it.id) })
    }

    fun iterStations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Iterator<Station> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return orderedEntries.filter(permitted).asSequence().map { requireStation(it.id) }.iterator()
    }

    fun search(name: String, limit: Long? = null, match: String? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return immutableList(Discovery.search(orderedEntries, name, limit, match, permitted).map { requireStation(it.id) })
    }

    fun bbox(south: Double, west: Double, north: Double, east: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return immutableList(Discovery.bbox(orderedEntries, south, west, north, east, limit, permitted).map { requireStation(it.id) })
    }

    fun near(lat: Double, lon: Double, radiusKm: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Nearby> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return immutableList(Discovery.near(orderedEntries, lat, lon, radiusKm, limit, permitted).map { (distance, entry) -> Nearby(requireStation(entry.id), distance) })
    }

    fun nearest(lat: Double, lon: Double, maxKm: Double? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Nearby? =
        near(lat, lon, maxKm ?: Double.POSITIVE_INFINITY, 1, country, type, kind, source, sourceType, includeFlagged, includeFallback).firstOrNull()

    private fun own(station: Station) {
        checkOpen()
        if (station.releaseOrigin !== origin) throw InvalidArgumentException("foreign station")
    }

    fun referenceStation(station: Station): Station? {
        own(station)
        if (!station.isSubordinate) return null
        return station.subordinateOffsets?.referenceStationId?.let { this.station(it) }
    }

    fun subordinatesOf(station: Station): List<Station> {
        own(station)
        return immutableList(orderedEntries.filter {
            it.status == "active" && it.summary["type"].optionalText() == "subordinate" &&
                it.summary["reference_station_id"].optionalText() == station.stationId
        }.map { requireStation(it.id) })
    }

    fun attribution(stations: List<Station>? = null): String {
        checkOpen()
        val licencesById = storedLicences.associateBy { it.licenceId }
        val ids = mutableSetOf<String>()
        fun alternative(offset: JsonValue) {
            val reference = entriesById[offset["reference_station_id"].optionalText()] ?: return
            val selected = reference.sets.firstOrNull {
                it["source"].optionalText() == "noaa" && it["quantity"].optionalText() == "water_level" &&
                    it["qc_status"].optionalText() in listOf("ok", "flagged")
            } ?: return
            val selectedId = selected["licence_id"].optionalText() ?: return
            val paths = listOfNotNull(selectedId, offset["licence_id"].optionalText())
            if (!commercialOnly || paths.all { licencesById[it]?.commercialUse == true }) ids.addAll(paths)
        }
        for (station in stations.orEmpty()) {
            own(station)
            for (wrapper in station.raw["subordinate_offset_alternatives"].optionalArray()) alternative(wrapper["offsets"])
        }
        if (stations.isNullOrEmpty()) {
            ids.addAll(storedLicences.filter { !commercialOnly || it.commercialUse }.map { it.licenceId })
        } else {
            for (station in stations) {
                var entry = entriesById.getValue(station.stationId)
                if (commercialOnly) {
                    val selectedId = discoveryEligibility.recommended(entry)
                    val selected = entry.sets.firstOrNull { it["set_id"].optionalText() == selectedId }
                    val licenceId = selected?.get("licence_id")?.optionalText()
                    if (licenceId != null) ids.add(licenceId) else alternative(station.raw["subordinate_offsets"])
                    continue
                }
                station.recommendedSet?.let { ids.add(it.licence.licenceId) }
                val seen = mutableSetOf<String>()
                var depth = 0
                while (depth++ < 16) {
                    if (!seen.add(entry.id)) break
                    entry.summary["offsets_licence_id"].optionalText()?.let(ids::add)
                    val reference = entriesById[entry.summary["reference_station_id"].optionalText()] ?: break
                    val selectedId = discoveryEligibility.recommended(reference)
                    val selected = reference.sets.firstOrNull { it["set_id"].optionalText() == selectedId }
                    val licenceId = selected?.get("licence_id")?.optionalText()
                    if (licenceId != null) { ids.add(licenceId); break }
                    entry = reference
                }
            }
        }
        if (commercialOnly) ids.retainAll(storedLicences.filter { it.commercialUse }.map { it.licenceId }.toSet())
        val chosen = ids.sorted().map { licencesById[it] ?: throw InvalidReleaseException("attribution licence unresolved") }
        val seen = mutableSetOf<String>()
        val parts = mutableListOf<String>()
        for (licence in chosen) {
            val provider = licence.raw["provider"].optionalText()
            if (provider == null) parts.add(licence.attribution)
            else if (seen.add(provider)) parts.add("$provider: ${licence.attribution}")
        }
        val identity = conceptDoi?.let { "doi:$it" } ?: "https://data.opentideconstants.org/OTC_$datestamp.json"
        var result = "Tidal constants: OpenTideConstants $datestamp, $identity, CC BY 4.0."
        if (parts.isNotEmpty()) result += " Sources: " + parts.joinToString("; ")
        val restricted = chosen.filter { !it.commercialUse }
        if (restricted.isNotEmpty()) result += ". Non-commercial use only: " + restricted.joinToString("; ") {
            "${it.raw["provider"].optionalText() ?: it.licenceId} (${it.spdx}, ${it.termsUrl ?: ""})"
        }
        return result
    }

    fun heights(station: Station, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = throw UnsupportedOperationException("SDK operation is not implemented")

    fun heights(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = throw UnsupportedOperationException("SDK operation is not implemented")

    fun heightsAt(station: Station, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = throw UnsupportedOperationException("SDK operation is not implemented")

    fun heightsAt(stationId: String, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries = throw UnsupportedOperationException("SDK operation is not implemented")

    fun extremes(station: Station, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList = throw UnsupportedOperationException("SDK operation is not implemented")

    fun extremes(stationId: String, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList = throw UnsupportedOperationException("SDK operation is not implemented")

    fun currents(station: Station, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries = throw UnsupportedOperationException("SDK operation is not implemented")

    fun currents(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries = throw UnsupportedOperationException("SDK operation is not implemented")

    fun currentEvents(station: Station, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList = throw UnsupportedOperationException("SDK operation is not implemented")

    fun currentEvents(stationId: String, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList = throw UnsupportedOperationException("SDK operation is not implemented")

    fun datums(station: Station, setId: String? = null, allSets: Boolean = false): DatumsResult = throw UnsupportedOperationException("SDK operation is not implemented")

    fun datums(stationId: String, setId: String? = null, allSets: Boolean = false): DatumsResult = throw UnsupportedOperationException("SDK operation is not implemented")

    fun ranges(station: Station, setId: String? = null): Ranges = throw UnsupportedOperationException("SDK operation is not implemented")

    fun ranges(stationId: String, setId: String? = null): Ranges = throw UnsupportedOperationException("SDK operation is not implemented")

    fun astroTable(id: String? = null): AstroTable? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun datumSources(station: Station, setId: String? = null): DatumSources = throw UnsupportedOperationException("SDK operation is not implemented")

    fun datumSources(stationId: String, setId: String? = null): DatumSources = throw UnsupportedOperationException("SDK operation is not implemented")
}
