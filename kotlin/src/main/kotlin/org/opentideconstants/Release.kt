// Generated from conformance/api.json.
@file:Suppress("UNUSED_PARAMETER")

package org.opentideconstants

import java.io.File
import java.time.Instant
import java.time.ZonedDateTime

/** The most tombstone merged_into links a station lookup follows; a longer chain is invalid_release. */
private const val MAX_REDIRECT_HOPS = 8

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
            .also { it.prefetchDocuments = { ids -> checkOpen(); (stationSource as? RecordPrefetcher)?.prefetch(ids) } }
    }

    private fun eligible(country: String?, type: String?, kind: String?, source: String?, sourceType: String?,
        includeFlagged: Boolean, includeFallback: Boolean): (IndexEntry) -> Boolean = { entry ->
        discoveryEligibility.eligible(entry, country, type, kind, source, sourceType, includeFlagged, includeFallback)
    }

    /**
     * The active station with this id, or null. A removed id whose tombstone names a merged_into station gives that
     * station, with [Station.redirectedFrom] set to the id asked for.
     */
    fun station(stationId: String): Station? = lookup(stationId).first

    fun requireStation(stationId: String): Station {
        val (station, removed) = lookup(stationId)
        if (station != null) return station
        if (removed != null) throw StationRemovedException("station removed", mapOf("tombstone" to removed.raw))
        throw StationNotFoundException("no station $stationId")
    }

    /** The active station with this id, or null; never follows merged_into (internal links and checks). */
    internal fun activeStation(stationId: String): Station? {
        checkOpen()
        val entry = entriesById[stationId] ?: return null
        if (entry.status != "active") return null
        val row = stationDocument(stationId)?.objectValue() ?: throw InvalidReleaseException("station data missing")
        val kind = Kind.entries.firstOrNull { it.value == entry.summary["kind"].optionalText() }
        return StationMaterializer.materialize(row, storedConventions, storedLicences, kind, discoveryEligibility.recommended(entry)).also { it.releaseOrigin = origin }
    }

    /**
     * (station, null) for an active id or a removed id whose merged_into links reach an active station; (null,
     * tombstone) for a removed id whose links end without one (the tombstone of the id asked for); (null, null) for an
     * unknown id. A loop, or more than MAX_REDIRECT_HOPS links, is invalid_release.
     */
    private fun lookup(stationId: String): Pair<Station?, Tombstone?> {
        activeStation(stationId)?.let { return it to null }
        val first = tombstone(stationId) ?: return null to null
        val chain = mutableListOf(stationId)
        var current: Tombstone? = first
        while (current != null) {
            val into = current.mergedInto
            if (into.isEmpty()) break
            if (into in chain) throw InvalidReleaseException("station $stationId: merged_into links loop: ${(chain + into).joinToString(" -> ")}")
            if (chain.size > MAX_REDIRECT_HOPS) throw InvalidReleaseException("station $stationId: more than $MAX_REDIRECT_HOPS merged_into links")
            chain += into
            activeStation(into)?.let { return it.redirected(stationId) to null }
            current = tombstone(into)
        }
        return null to first
    }

    fun tombstone(stationId: String): Tombstone? {
        checkOpen()
        if (entriesById[stationId]?.status != "removed") return null
        val row = stationDocument(stationId)?.objectValue() ?: throw InvalidReleaseException("station data missing")
        return Tombstone(stationId, row["name"].optionalText(), StationStatus.REMOVED,
            row["removed_in"].requiredText(), RemovedReason.entries.firstOrNull { it.value == row["removed_reason"].optionalText() } ?: RemovedReason.OTHER,
            row["merged_into"].optionalText() ?: "", row["detail"].optionalText(), row)
    }

    fun stationByAlias(system: String, aliasId: String): Station? {
        checkOpen()
        return Discovery.alias(orderedEntries, system, aliasId)?.let { activeStation(it.id) }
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
        return immutableList(Discovery.search(orderedEntries, name, limit, match, { discoveryEligibility.prepare(it) }, permitted).map { requireStation(it.id) })
    }

    fun bbox(south: Double, west: Double, north: Double, east: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return immutableList(Discovery.bbox(orderedEntries, south, west, north, east, limit, { discoveryEligibility.prepare(it) }, permitted).map { requireStation(it.id) })
    }

    fun near(lat: Double, lon: Double, radiusKm: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Nearby> {
        checkOpen()
        val permitted = eligible(country, type, kind, source, sourceType, includeFlagged, includeFallback)
        return immutableList(Discovery.near(orderedEntries, lat, lon, radiusKm, limit, { discoveryEligibility.prepare(it) }, permitted).map { (distance, entry) -> Nearby(requireStation(entry.id), distance) })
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
        return station.subordinateOffsets?.referenceStationId?.let { activeStation(it) }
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
            if (commercialOnly && commercialBasis == "strict") {
                val (_, selected) = try { referenceForOffset(offset, Quantity.WATER_LEVEL) }
                catch (_: ReferenceUnavailableException) { return }
                ids.add(selected.licence.licenceId)
                offset["licence_id"].optionalText()?.let(ids::add)
                return
            }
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
                    if (commercialBasis == "strict" && (station.isTide || station.isCurrent || station.isSubordinate)) {
                        val current = station.isCurrent || station.raw["current_offsets"].optionalArray().isNotEmpty()
                        for (eventDefaults in if (current) listOf(true) else listOf(true, false)) {
                            val route = try {
                                if (current) currentPrediction(station, null, null, null)
                                else tidePrediction(station, null, null, null, eventDefaults)
                            }
                            catch (_: NoConstantsException) { null }
                            catch (_: ReferenceUnavailableException) { null }
                            if (route != null) {
                                ids.add(route.constants.licence.licenceId)
                                route.offsets?.get("licence_id")?.optionalText()?.let(ids::add)
                            }
                        }
                        continue
                    }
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
        var result = "Tidal constants: OpenTideConstants $datestamp, $identity."
        if (parts.isNotEmpty()) result += " Sources: " + parts.joinToString("; ")
        val restricted = chosen.filter { !it.commercialUse }
        if (restricted.isNotEmpty()) result += ". Non-commercial use only: " + restricted.joinToString("; ") {
            "${it.raw["provider"].optionalText() ?: it.licenceId} (${it.spdx}, ${it.termsUrl ?: ""})"
        }
        return result
    }

    private fun predictionUnits(units: String) {
        if (units != "meters" && units != "feet") throw InvalidArgumentException("unsupported prediction units")
    }

    private fun predictionInstant(time: Instant) {
        if (time.epochSecond < -62135596800L || time.epochSecond >= 253402300800L) throw InvalidArgumentException("instant outside supported range")
    }

    private fun predictionWindow(start: Instant, stop: Instant, stepS: Long? = null) {
        predictionInstant(start)
        predictionInstant(stop)
        if (start.epochSecond > stop.epochSecond) throw InvalidArgumentException("start must not be after stop")
        if (stepS != null && stepS <= 0) throw InvalidArgumentException("step_s must be a positive integer")
    }

    private data class PredictionRoute(val station: Station, val constants: ConstantSet, val selection: DatumFoundation.ProfileSelection?,
        val offsets: JsonValue? = null, val reference: Station? = null, val monthly: MonthlyPrediction.Binding? = null)

    private fun referenceForOffset(offsets: JsonValue, quantity: Quantity): Pair<Station, ConstantSet> {
        val id = offsets["reference_station_id"].optionalText() ?: ""
        val reference = activeStation(id) ?: throw ReferenceUnavailableException("reference $id has no usable set", mapOf("reference_station_id" to id))
        val referenceBin = (offsets["reference_bin"] as? JsonValue.Integer)?.value
        val candidates = reference.constantSets(includeNoConstants = true).filter { set ->
            set.quantity == quantity && set.qcStatus in listOf(QcStatus.OK, QcStatus.FLAGGED) &&
                (if (quantity == Quantity.WATER_LEVEL) set.source == "noaa" else set.raw["current_bins"].optionalArray().any { (it["bin"] as? JsonValue.Integer)?.value == referenceBin })
        }
        val constants = candidates.firstOrNull { set ->
            !commercialOnly || commercialBasis != "strict" || (set.licence.commercialUse && !licenceReadingDisallowed(set))
        } ?: run {
            val blocked = candidates.firstOrNull { commercialOnly && !it.licence.commercialUse }
            if (blocked != null) throw ReferenceUnavailableException("commercial_only refuses reference licence ${blocked.licence.licenceId}", mapOf("reference_station_id" to id))
            throw ReferenceUnavailableException("reference $id has no usable set", mapOf("reference_station_id" to id))
        }
        if (commercialOnly) {
            for (licenceId in listOfNotNull(offsets["licence_id"].optionalText(), constants.licence.licenceId)) {
                if (licence(licenceId)?.commercialUse != true) throw ReferenceUnavailableException("commercial_only refuses reference licence $licenceId", mapOf("reference_station_id" to id))
            }
        }
        return reference to constants
    }

    private fun tidePrediction(station: Station, setId: String?, offsetId: String?, profile: String?, eventDefaults: Boolean): PredictionRoute {
        own(station)
        val actual = requireStation(station.stationId)
        var selection = DatumFoundation.profileSelection(profile, actual, setId, offsetId)
        var routeSelection = selection
        val selected = chosenPredictionSet(actual, selection.setId, profile == null && setId == null && offsetId == null)
        if (selection.setId != null && selected != null && selection.setId != selected.setId) {
            selection = selection.copy(
                setId = selected.setId,
                effective = null,
                selectionStatus = "unmeasured",
                selectionEvidence = null
            )
            routeSelection = selection
        }
        var offsets: JsonValue? = null
        var explicit = selection.offsetId != null
        if (selection.offsetId != null) {
            if (selection.offsetId.startsWith("${actual.stationId}/observed-monthly/")) {
                val monthly = MonthlyPrediction.select(actual, selection.offsetId)
                    ?: throw InvalidArgumentException("offset_id ${selection.offsetId} is not an authenticated monthly profile of ${actual.stationId}")
                val model = chosenPredictionSet(actual, monthly.model.setId) ?: throw NoConstantsException("no usable constants")
                val sourceLicence = monthly.source["licence_id"].optionalText()
                if (commercialOnly && (sourceLicence == null || licence(sourceLicence)?.commercialUse != true)) {
                    throw InvalidArgumentException("commercial_only refuses offset_id ${selection.offsetId}")
                }
                return PredictionRoute(actual, model, selection, monthly = monthly)
            }
            offsets = if (actual.subordinateOffsets?.offsetId == selection.offsetId) actual.raw["subordinate_offsets"] else
                actual.raw["subordinate_offset_alternatives"].optionalArray().firstOrNull { it["offset_id"].optionalText() == selection.offsetId }?.get("offsets")
            if (offsets == null) throw InvalidArgumentException("offset_id ${selection.offsetId} is not a profile of ${actual.stationId}")
        }
        val usable = selected != null && selected.qcStatus in listOf(QcStatus.OK, QcStatus.FLAGGED)
        val defaultOffsets = actual.raw["subordinate_offsets"]
        if (offsets == null && eventDefaults && setId == null && offsetId == null && profile == null &&
            actual.raw["prediction_profiles"] === JsonValue.Null && actual.isSubordinate && selected != null &&
            selected.source == "fes2022" && selected.sourceType == SourceType.MODEL && selected.quantity == Quantity.WATER_LEVEL &&
            selected.qcStatus == QcStatus.FLAGGED && selected.raw["fallback"] !== JsonValue.Null && defaultOffsets !== JsonValue.Null &&
            defaultOffsets["offset_id"] === JsonValue.Null && defaultOffsets["vintage"] === JsonValue.Null &&
            defaultOffsets["fallback"]["reason"].optionalText() != "historical_offsets") {
            offsets = defaultOffsets
            explicit = true
            routeSelection = selection.copy(offsetId = actual.subordinateOffsets?.offsetId
                ?: throw InvalidReleaseException("missing subordinate offset identity"))
        }
        if (offsets == null && selection.setId == null && !usable && actual.isSubordinate && defaultOffsets !== JsonValue.Null) offsets = defaultOffsets
        if (offsets != null) {
            val adjustedType = offsets["height_adjusted_type"].optionalText()
            if (adjustedType != "R" && adjustedType != "A") throw InvalidArgumentException("height_adjusted_type $adjustedType is not R or A")
            if (offsets["offset_id"] !== JsonValue.Null) {
                if (historicalOffsetsPolicy == "exclude") {
                    HistoricalOffsets.validate(offsets)
                    throw HistoricalOffsetsExcludedException("historical offsets are excluded")
                }
                val (reference, constants) = referenceForOffset(offsets, Quantity.WATER_LEVEL)
                val entry = checkNotNull(entriesById[actual.stationId])
                val betterPath = !explicit && (usable || DiscoveryEligibility(orderedEntries,
                    storedLicences.associateBy { it.licenceId }, storedConventions.associateBy { it.conventionId },
                    "exclude", commercialOnly, commercialBasis,
                    stationSource == null || (stationSource as? StationIndex)?.rebuilt == true, ::stationDocument)
                    .eligible(entry, includeFlagged = false, includeFallback = false))
                HistoricalPrediction.select(offsets, historicalOffsetsPolicy, storedLicences.associateBy { it.licenceId },
                    storedConventions.associateBy { it.conventionId }, constants.raw.objectValue(), betterPath, explicit, commercialOnly,
                    document["astro_tables"].optionalArray())
                return PredictionRoute(actual, constants, if (explicit) routeSelection else null, offsets, reference)
            }
            val (reference, constants) = referenceForOffset(offsets, Quantity.WATER_LEVEL)
            return PredictionRoute(actual, constants, if (explicit) routeSelection else null, offsets, reference)
        }
        if (!usable) {
            if (actual.isSubordinate && actual.raw["current_offsets"].optionalArray().isNotEmpty()) throw QuantityMismatchException("current offsets need current")
            throw NoConstantsException("no usable constants" + if (commercialOnly) " (commercial_only)" else "")
        }
        return PredictionRoute(actual, selected, selection)
    }

    fun heights(station: Station, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries {
        checkOpen(); predictionUnits(units); predictionWindow(start, stop, stepS)
        val route = tidePrediction(station, setId, offsetId, profile, false)
        val times = PredictionEngine.timeGrid(start, stop, stepS)
        return if (route.offsets != null) SubordinateEngine.heights(this, route.station, route.offsets, route.reference!!, route.constants, times, datum, units, route.selection)
        else PredictionEngine.heights(this, route.station, route.constants, times, datum, units, profile, route.selection, route.monthly)
    }

    fun heights(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries {
        checkOpen(); predictionUnits(units); predictionWindow(start, stop, stepS)
        return heights(requireStation(stationId), start, stop, stepS, datum, setId, offsetId, units, profile)
    }

    fun heightsAt(station: Station, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries {
        checkOpen(); predictionUnits(units); times.forEach(::predictionInstant)
        val route = tidePrediction(station, setId, offsetId, profile, false)
        return if (route.offsets != null) SubordinateEngine.heights(this, route.station, route.offsets, route.reference!!, route.constants, times, datum, units, route.selection)
        else PredictionEngine.heights(this, route.station, route.constants, times, datum, units, profile, route.selection, route.monthly)
    }

    fun heightsAt(stationId: String, times: List<Instant>, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): HeightSeries {
        checkOpen(); predictionUnits(units); times.forEach(::predictionInstant)
        return heightsAt(requireStation(stationId), times, datum, setId, offsetId, units, profile)
    }

    fun extremes(station: Station, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList {
        checkOpen(); predictionUnits(units); predictionWindow(start, stop)
        val route = tidePrediction(station, setId, offsetId, profile, true)
        return if (route.offsets != null) SubordinateEngine.extremes(this, route.station, route.offsets, route.reference!!, route.constants, start, stop, datum, units, route.selection)
        else PredictionEngine.extremes(this, route.station, route.constants, start, stop, datum, units, profile, route.selection, route.monthly)
    }

    fun extremes(stationId: String, start: Instant, stop: Instant, datum: String? = null, setId: String? = null, offsetId: String? = null, units: String = "meters", profile: String? = null): ExtremeList {
        checkOpen(); predictionUnits(units); predictionWindow(start, stop)
        return extremes(requireStation(stationId), start, stop, datum, setId, offsetId, units, profile)
    }

    private fun currentUnits(units: String) {
        if (units != "m/s" && units != "knots") throw InvalidArgumentException("unsupported prediction units")
    }

    private fun currentPrediction(station: Station, setId: String?, binNumber: Long?, profile: String?): PredictionRoute {
        own(station)
        val actual = requireStation(station.stationId)
        var selection = DatumFoundation.profileSelection(profile, actual, setId, null)
        if (binNumber != null && binNumber !in 1L..9007199254740991L) throw InvalidArgumentException("bin_number must be an integer from 1 to 2^53 - 1")
        if (selection.offsetId != null) throw UnsupportedException("named current offset profiles are not implemented")
        val selected = chosenPredictionSet(actual, selection.setId, profile == null && setId == null)
        if (selection.setId != null && selected != null && selection.setId != selected.setId) {
            selection = selection.copy(setId = selected.setId, requested = null, effective = null, selectionStatus = null, selectionEvidence = null)
        }
        val usable = selected != null && selected.qcStatus in listOf(QcStatus.OK, QcStatus.FLAGGED)
        val offsets = actual.raw["current_offsets"].optionalArray()
        if (selection.setId == null && !usable && actual.isSubordinate && actual.raw["subordinate_offsets"] !== JsonValue.Null) {
            throw QuantityMismatchException("tide offsets need water_level")
        }
        val harmonicBins = if (usable && selected?.quantity == Quantity.CURRENT) selected.raw["current_bins"].optionalArray() else emptyList()
        val bin = binNumber ?: (actual.raw["default_current_bin"] as? JsonValue.Integer)?.value ?:
            (if (harmonicBins.isEmpty()) offsets else harmonicBins).mapNotNull { (it["bin"] as? JsonValue.Integer)?.value }.minOrNull()
        val ownBin = harmonicBins.any { (it["bin"] as? JsonValue.Integer)?.value == bin }
        val mixed = selection.setId == null && !ownBin && offsets.any { (it["bin"] as? JsonValue.Integer)?.value == bin }
        if ((selection.setId == null && !usable && actual.isSubordinate && offsets.isNotEmpty()) || mixed) {
            val row = offsets.firstOrNull { (it["bin"] as? JsonValue.Integer)?.value == bin } ?: throw BinNotFoundException("bin_number $bin is not available")
            val (reference, constants) = referenceForOffset(row, Quantity.CURRENT)
            return PredictionRoute(actual, constants, null, row, reference)
        }
        if (!usable) {
            if (actual.isSubordinate && actual.raw["subordinate_offsets"] !== JsonValue.Null) throw QuantityMismatchException("tide offsets need water_level")
            throw NoConstantsException("no usable constants")
        }
        return PredictionRoute(actual, selected, selection)
    }

    fun currents(station: Station, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries {
        checkOpen(); currentUnits(units); predictionWindow(start, stop, stepS)
        val route = currentPrediction(station, setId, binNumber, profile)
        if (route.offsets != null) throw ExtremesOnlyException("subordinate currents provide events only")
        return CurrentEngine.currents(this, route.station, route.constants, start, stop, stepS, binNumber, units, route.selection)
    }

    fun currents(stationId: String, start: Instant, stop: Instant, stepS: Long = 600, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentSeries {
        checkOpen(); currentUnits(units); predictionWindow(start, stop, stepS)
        return currents(requireStation(stationId), start, stop, stepS, binNumber, setId, units, profile)
    }

    fun currentEvents(station: Station, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList {
        checkOpen(); currentUnits(units); predictionWindow(start, stop)
        val route = currentPrediction(station, setId, binNumber, profile)
        return if (route.offsets != null) SubordinateEngine.currentEvents(this, route.station, route.offsets, route.reference!!, route.constants, start, stop, units, route.selection)
        else CurrentEngine.events(this, route.station, route.constants, start, stop, binNumber, units, route.selection)
    }

    fun currentEvents(stationId: String, start: Instant, stop: Instant, binNumber: Long? = null, setId: String? = null, units: String = "m/s", profile: String? = null): CurrentEventList {
        checkOpen(); currentUnits(units); predictionWindow(start, stop)
        return currentEvents(requireStation(stationId), start, stop, binNumber, setId, units, profile)
    }

    private fun licenceReadingDisallowed(constants: ConstantSet): Boolean =
        commercialOnly && commercialBasis == "strict" && constants.raw["fallback"]["reason"].optionalText() == "licence_reading"

    private fun chosenPredictionSet(station: Station, setId: String?, implicit: Boolean = false): ConstantSet? {
        val recommended = (if (setId == null) station.recommendedSet else station.constantSet(setId))
            ?: if (setId != null) throw InvalidArgumentException("set_id $setId is not a set of ${station.stationId}") else return null
        if (setId == null || (implicit && commercialOnly && commercialBasis == "strict")) {
            if (!commercialOnly || (recommended.licence.commercialUse && !licenceReadingDisallowed(recommended))) return recommended
            for (status in listOf(QcStatus.OK, QcStatus.FLAGGED)) {
                station.constantSets(includeNoConstants = true).firstOrNull {
                    it.quantity == recommended.quantity && it.qcStatus == status && it.licence.commercialUse && !licenceReadingDisallowed(it)
                }?.let { return it }
            }
            return null
        }
        val selected = recommended
        if (commercialOnly && (!selected.licence.commercialUse || licenceReadingDisallowed(selected))) {
            throw InvalidArgumentException("commercial_only refuses set_id $setId")
        }
        return selected
    }

    private fun chosenDatumSet(station: Station, setId: String?): ConstantSet? {
        if (setId == null) return station.recommendedSet
        val selected = station.constantSet(setId) ?: throw InvalidArgumentException("set_id $setId is not a set of ${station.stationId}")
        if (commercialOnly && !selected.licence.commercialUse) throw InvalidArgumentException("commercial_only refuses set_id $setId")
        return selected
    }

    private fun effectiveDatum(station: Station, constants: ConstantSet): JsonValue {
        val original = constants.raw["datum"]
        var fields = (original as? JsonValue.Object)?.values ?: emptyMap()
        var named = (original["named"] as? JsonValue.Object)?.values ?: emptyMap()
        var basis = (original["basis"] as? JsonValue.Object)?.values ?: emptyMap()
        var changed = false
        for (name in listOf("mhhw", "mllw")) {
            val effective = DatumFoundation.ticonEffectiveDatum(station.stationId, station.raw, constants.raw, name) ?: continue
            named = named + (name to effective["named"][name])
            basis = basis + (name to effective["basis"][name])
            changed = true
        }
        val noaa = DatumFoundation.noaaPublishedDatum(station.raw, constants.raw, "stnd")
        if (noaa != null && "stnd" !in named) {
            named = named + ("stnd" to noaa["named"]["stnd"])
            basis = basis + ("stnd" to noaa["basis"]["stnd"])
            changed = true
        }
        if (!changed) return original
        fields = fields + ("named" to JsonValue.Object(named)) + ("basis" to JsonValue.Object(basis))
        return JsonValue.Object(fields)
    }

    fun datums(station: Station, setId: String? = null, allSets: Boolean = false): DatumsResult {
        own(station)
        val actual = requireStation(station.stationId)
        if (allSets) return DatumsResult.All(immutableList(actual.constantSets(includeNoConstants = true).map {
            DatumFoundation.datumInfo(it.setId, effectiveDatum(actual, it))
        }))
        val selected = chosenDatumSet(actual, setId)
        if (selected != null) return DatumsResult.One(DatumFoundation.datumInfo(selected.setId, effectiveDatum(actual, selected)))
        val offsets = actual.raw["subordinate_offsets"]
        if (offsets === JsonValue.Null) return DatumsResult.One(null)
        return DatumsResult.One(DatumFoundation.datumInfo(null, offsets["datum"]))
    }

    fun datums(stationId: String, setId: String? = null, allSets: Boolean = false): DatumsResult =
        datums(requireStation(stationId), setId, allSets)

    fun ranges(station: Station, setId: String? = null): Ranges =
        DatumFoundation.ranges((datums(station, setId) as DatumsResult.One).info)

    fun ranges(stationId: String, setId: String? = null): Ranges =
        DatumFoundation.ranges((datums(stationId, setId) as DatumsResult.One).info)

    fun astroTable(id: String? = null): AstroTable? {
        checkOpen()
        val selected = id ?: document["conventions"].optionalArray().firstNotNullOfOrNull { it["astro_table_id"].optionalText() }
            ?: return null
        val table = document["astro_tables"].optionalArray().firstOrNull { it["astro_table_id"].optionalText() == selected }
            ?.objectValue() ?: return null
        AstroMath.validate(table)
        val first = (table["first_year"] as JsonValue.Integer).value
        val last = (table["last_year"] as JsonValue.Integer).value
        return AstroTable(immutableList(listOf(first, last)), table)
    }

    fun datumSources(station: Station, setId: String? = null): DatumSources {
        own(station)
        val actual = requireStation(station.stationId)
        return DatumFoundation.datumSources(this, actual, chosenDatumSet(actual, setId), setId)
    }

    fun datumSources(stationId: String, setId: String? = null): DatumSources = datumSources(requireStation(stationId), setId)
}
