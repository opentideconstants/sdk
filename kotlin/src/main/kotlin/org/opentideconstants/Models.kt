// Generated from conformance/api.json.
@file:Suppress("UNUSED_PARAMETER")

package org.opentideconstants

import java.time.Instant
import java.time.ZonedDateTime

class ReleaseInfo internal constructor(
    val datestamp: String,
    val formatVersion: String,
    val conceptDoi: String?,
    val zenodoVersionDoi: String?,
    val contentSha256: String,
    val files: List<FileInfo>
) {
}

class FileInfo internal constructor(
    val name: String,
    val url: String?,
    val size: Long?,
    val sha256: String?
) {
}

class Station internal constructor(
    val stationId: String,
    val name: String?,
    val country: String?,
    val lat: Double,
    val lon: Double,
    val type: StationType,
    val kind: Kind?,
    val timezone: String?,
    val aliases: Map<String, List<String>>,
    val status: StationStatus,
    val isReference: Boolean,
    val isSubordinate: Boolean,
    val isTide: Boolean,
    val isCurrent: Boolean,
    val recommendedSet: ConstantSet?,
    val subordinateOffsets: SubordinateOffsets?,
    val validation: List<Validation>,
    val raw: JsonValue,
    val recommendedIsFallback: Boolean?,
    val subordinateOffsetAlternatives: List<SubordinateOffsets>,
    val sourceRecords: List<SourceRecord>,
    sets: List<ConstantSet> = emptyList()
) {
    internal var releaseOrigin: Any? = null
    private val sets = immutableList(sets)
    private var redirectSource: String? = null

    /** The id asked for when a lookup followed tombstone merged_into links to this station; null for a direct lookup. */
    val redirectedFrom: String? get() = redirectSource

    /** A copy of this station for a lookup of the removed id [fromId] that followed merged_into links here. */
    internal fun redirected(fromId: String): Station = Station(stationId, name, country, lat, lon, type, kind, timezone, aliases,
        status, isReference, isSubordinate, isTide, isCurrent, recommendedSet, subordinateOffsets, validation, raw,
        recommendedIsFallback, subordinateOffsetAlternatives, sourceRecords, sets).also {
        it.releaseOrigin = releaseOrigin
        it.redirectSource = fromId
    }

    fun constantSets(includeNoConstants: Boolean = false): List<ConstantSet> =
        immutableList(sets.filter { includeNoConstants || it.qcStatus != QcStatus.NO_CONSTANTS })

    fun constantSet(setId: String): ConstantSet? = sets.firstOrNull { it.setId == setId }
}

class Tombstone internal constructor(
    val stationId: String,
    val name: String?,
    val status: StationStatus,
    val removedIn: String,
    val removedReason: RemovedReason,
    val mergedInto: String,
    val detail: String?,
    val raw: JsonValue
) {
}

class ConstantSet internal constructor(
    val setId: String,
    val source: String?,
    val sourceType: SourceType,
    val quantity: Quantity,
    val sourceRecordId: String?,
    val sourceVersion: String?,
    val recordSpan: RecordSpan?,
    val datum: Datum?,
    val qcStatus: QcStatus,
    val qcFlags: List<QcFlag>,
    val droppedConstituents: List<DroppedConstituent>,
    val timeBase: TimeBase?,
    val isRecommended: Boolean,
    val convention: Convention,
    val licence: Licence,
    val provenance: Provenance,
    val validation: List<Validation>,
    val constituents: List<Constituent>,
    val raw: JsonValue,
    val fallback: Fallback?
) {
    fun constituent(name: String): Constituent? = constituents.firstOrNull { it.name == name }
}

class Constituent internal constructor(
    val name: String,
    val sourceName: String?,
    val doodson: String?,
    val speedDegPerHour: Double,
    val amplitudeM: Double,
    val phaseDeg: Double,
    val ampUncertaintyM: Double?,
    val phaseUncertaintyDeg: Double?,
    val keptReason: String?,
    val raw: JsonValue
) {
}

class Convention internal constructor(
    val conventionId: String,
    val phaseReference: PhaseReference,
    val utcOffsetHours: Double?,
    val v0Model: String,
    val nodalHandling: NodalHandling,
    val nodalFormulaIds: JsonValue?,
    val constituentTableVersion: String,
    val tablesSha256: String?,
    val canary: JsonValue?,
    val raw: JsonValue
) {
}

class Licence internal constructor(
    val licenceId: String,
    val spdx: String,
    val provider: String,
    val citation: String?,
    val attribution: String,
    val url: String?,
    val commercialUse: Boolean,
    val restriction: String?,
    val termsUrl: String?,
    val raw: JsonValue
) {
}

class Provenance internal constructor(
    val adapterVersion: String?,
    val inputSha256: List<String>?,
    val selectionReason: String?,
    val decision: JsonValue?,
    val build: ProvenanceBuild?,
    val carriedFromRelease: String?,
    val raw: JsonValue
) {
}

class ProvenanceBuild internal constructor(
    val buildCommit: String?,
    builtAt: Instant?,
    fetchedAt: Instant?,
    val runId: String?,
    val toolVersions: JsonValue?
) {
    val builtAt: Instant? = builtAt?.let { Instant.ofEpochSecond(it.epochSecond) }
    val fetchedAt: Instant? = fetchedAt?.let { Instant.ofEpochSecond(it.epochSecond) }
}

class TimeBase internal constructor(
    val code: TimeBaseCode?,
    val reason: String?,
    val declared: String?,
    val published: String?,
    val correction: JsonValue?,
    val monthsDropped: List<String>,
    val decidedIn: String?,
    val decidedBuildCommit: String?,
    val evidence: JsonValue
) {
}

class QcFlag internal constructor(
    val flag: QcFlagName?,
    val reason: String?,
    val values: JsonValue?
) {
}

class DroppedConstituent internal constructor(
    val name: String?,
    val droppedReason: DroppedReason?,
    val detail: String?
) {
}

class Validation internal constructor(
    val setId: String?,
    val referenceSource: String?,
    val referenceStation: String?,
    val referenceDistanceKm: Double?,
    val window: String?,
    val timeMaeMin: Double,
    val timeP95Min: Double?,
    val timeBiasMin: Double?,
    val heightMaeM: Double,
    val rangeErrorM: Double?,
    val missedEvents: Long?,
    val extraEvents: Long?,
    val previousRelease: JsonValue?
) {
}

class SubordinateOffsets internal constructor(
    val referenceStationId: String,
    val timeOffsetHighMin: Double?,
    val timeOffsetLowMin: Double?,
    val heightOffsetHigh: Double?,
    val heightOffsetLow: Double?,
    val heightAdjustedType: HeightAdjustedType,
    val licenceId: String?,
    val offsetId: String?,
    val source: String?,
    val sourceType: SourceType?,
    val sourceVersion: String?,
    val sourceRecordId: String?,
    val qcStatus: QcStatus?,
    val qcFlags: List<QcFlag>,
    val fallback: Fallback?,
    val vintage: HistoricalOffsetVintage?,
    val provenance: HistoricalOffsetProvenance?
) {
}

class Nearby internal constructor(
    val station: Station,
    val distanceKm: Double
) {
}

class UpdateResult internal constructor(
    val updated: Boolean,
    val from: String?,
    val to: String?
) {
}

class RecordSpan internal constructor(
    start: Instant?,
    end: Instant?,
    val goodSamples: Long?
) {
    val start: Instant? = start?.let { Instant.ofEpochSecond(it.epochSecond) }
    val end: Instant? = end?.let { Instant.ofEpochSecond(it.epochSecond) }
}

class Datum internal constructor(
    val mslOffsetM: Double?,
    val named: JsonValue?
) {
}

class Stats internal constructor(
    val type: Map<String, Long>,
    val kind: Map<String, Long>,
    val country: Map<String, Long>,
    val source: Map<String, Long>,
    val qcStatus: Map<String, Long>
) {
}

class AstroTable internal constructor(
    val validRange: List<Long>,
    private val raw: JsonValue.Object
) {
    private fun seconds(at: Instant): Long {
        val value = at.epochSecond
        if (value < -62135596800L || value >= 253402300800L) throw InvalidArgumentException("instant outside supported range")
        return value
    }

    private fun annual(name: String, year: Long, key: String): Double {
        val row = AstroMath.row(raw, name)
        val first = validRange[0]
        val last = validRange[1]
        if (year < first || year > last) throw TimeOutOfRangeException("year $year is outside the astro table", mapOf("first_year" to first, "last_year" to last))
        return row[key].arrayValue()[(year - first).toInt()].optionalNumber()!!
    }

    fun equilibriumArgument(name: String, at: Instant): Double = AstroMath.equilibrium(raw, name, seconds(at))

    fun nodeFactor(name: String, at: Instant): Double = AstroMath.nodeFactor(raw, name, seconds(at))

    fun equilibriumForYear(name: String, year: Long): Double = annual(name, year, "v0u_deg")

    fun nodeFactorForYear(name: String, year: Long): Double = annual(name, year, "f")
}

class HeightPoint internal constructor(
    time: Instant,
    val heightM: Double,
    val localTime: String?,
    val utcOffsetS: Long?,
    val units: String = "meters",
    val height: Double
) {
    val time: Instant = Instant.ofEpochSecond(time.epochSecond)
    internal var localZoneName: String? = null
    fun localDatetime(): ZonedDateTime? = Local.localDatetime(time, localTime, localZoneName)
}

class Extreme internal constructor(
    time: Instant,
    val type: ExtremeType,
    val heightM: Double,
    val localTime: String?,
    val utcOffsetS: Long?,
    val units: String = "meters",
    val height: Double
) {
    val time: Instant = Instant.ofEpochSecond(time.epochSecond)
    internal var localZoneName: String? = null
    fun localDatetime(): ZonedDateTime? = Local.localDatetime(time, localTime, localZoneName)
}

class CurrentPoint internal constructor(
    time: Instant,
    val velocityMajorMs: Double,
    val velocityMinorMs: Double,
    val speedMs: Double,
    val directionDeg: Double?,
    val localTime: String?,
    val utcOffsetS: Long?,
    val units: String = "m/s",
    val velocityMajor: Double,
    val velocityMinor: Double,
    val speed: Double
) {
    val time: Instant = Instant.ofEpochSecond(time.epochSecond)
    internal var localZoneName: String? = null
    fun localDatetime(): ZonedDateTime? = Local.localDatetime(time, localTime, localZoneName)
}

class CurrentEvent internal constructor(
    time: Instant,
    val type: CurrentEventType,
    val velocityMs: Double,
    val directionDeg: Double?,
    val localTime: String?,
    val utcOffsetS: Long?,
    val units: String = "m/s",
    val velocity: Double
) {
    val time: Instant = Instant.ofEpochSecond(time.epochSecond)
    internal var localZoneName: String? = null
    fun localDatetime(): ZonedDateTime? = Local.localDatetime(time, localTime, localZoneName)
}

class HeightSeries internal constructor(
    val requestedProfile: String?,
    val resolvedProfile: String?,
    val selectionStatus: String?,
    val selectionEvidence: String?,
    val source: String?,
    val items: List<HeightPoint>,
    val stationId: String?,
    val timezone: String?,
    val method: PredictionMethod?,
    val setId: String?,
    val conventionId: String?,
    val astroTableId: String?,
    val referenceStationId: String?,
    val referenceBin: Long?,
    val datum: String?,
    val datumName: String?,
    val datumKind: String?,
    val datumUncertaintyM: Double?,
    val tz: String?,
    val tzVersion: String?,
    val release: String?,
    val algorithm: String?,
    val offsetId: String?,
    val offsetSource: String?,
    val offsetSourceVersion: String?,
    val historicalOffsets: Boolean,
    val currentValidity: String?,
    val currentAccuracy: String?,
    val referenceSetId: String?,
    val referenceSourceVersion: String?,
    val reference2020Equivalence: String?,
    val sourceNote: String?,
    val units: String = "meters"
) {
    fun toLocal(tz: String = "station"): HeightSeries = Local.localize(this, tz)
}

class ExtremeList internal constructor(
    val requestedProfile: String?,
    val resolvedProfile: String?,
    val selectionStatus: String?,
    val selectionEvidence: String?,
    val source: String?,
    val items: List<Extreme>,
    val stationId: String?,
    val timezone: String?,
    val method: PredictionMethod?,
    val setId: String?,
    val conventionId: String?,
    val astroTableId: String?,
    val referenceStationId: String?,
    val referenceBin: Long?,
    val datum: String?,
    val datumName: String?,
    val datumKind: String?,
    val datumUncertaintyM: Double?,
    val tz: String?,
    val tzVersion: String?,
    val release: String?,
    val algorithm: String?,
    val offsetId: String?,
    val offsetSource: String?,
    val offsetSourceVersion: String?,
    val historicalOffsets: Boolean,
    val currentValidity: String?,
    val currentAccuracy: String?,
    val referenceSetId: String?,
    val referenceSourceVersion: String?,
    val reference2020Equivalence: String?,
    val sourceNote: String?,
    val units: String = "meters"
) {
    fun toLocal(tz: String = "station"): ExtremeList = Local.localize(this, tz)
}

class CurrentSeries internal constructor(
    val requestedProfile: String?,
    val resolvedProfile: String?,
    val selectionStatus: String?,
    val selectionEvidence: String?,
    val source: String?,
    val items: List<CurrentPoint>,
    val stationId: String?,
    val timezone: String?,
    val method: PredictionMethod?,
    val setId: String?,
    val conventionId: String?,
    val astroTableId: String?,
    val referenceStationId: String?,
    val referenceBin: Long?,
    val datum: String?,
    val datumName: String?,
    val datumKind: String?,
    val datumUncertaintyM: Double?,
    val binNumber: Long?,
    val tz: String?,
    val tzVersion: String?,
    val release: String?,
    val algorithm: String?,
    val units: String = "m/s"
) {
    fun toLocal(tz: String = "station"): CurrentSeries = Local.localize(this, tz)
}

class CurrentEventList internal constructor(
    val requestedProfile: String?,
    val resolvedProfile: String?,
    val selectionStatus: String?,
    val selectionEvidence: String?,
    val source: String?,
    val items: List<CurrentEvent>,
    val stationId: String?,
    val timezone: String?,
    val method: PredictionMethod?,
    val setId: String?,
    val conventionId: String?,
    val astroTableId: String?,
    val referenceStationId: String?,
    val referenceBin: Long?,
    val datum: String?,
    val datumName: String?,
    val datumKind: String?,
    val datumUncertaintyM: Double?,
    val binNumber: Long?,
    val omittedEventTypes: List<CurrentEventType>?,
    val tz: String?,
    val tzVersion: String?,
    val release: String?,
    val algorithm: String?,
    val units: String = "m/s"
) {
    fun toLocal(tz: String = "station"): CurrentEventList = Local.localize(this, tz)
}

class DatumInfo internal constructor(
    val setId: String?,
    val zero: String?,
    val zeroName: String?,
    val chartDatum: String?,
    val mslOffsetM: Double?,
    val levels: List<DatumLevel>
) {
}

class DatumLevel internal constructor(
    val key: String?,
    val valueM: Double,
    val aboveChartM: Double?,
    val kind: String?,
    val method: String?,
    val sourceName: String?,
    val epoch: JsonValue?,
    val dataSpan: JsonValue?,
    val controlStationId: String?,
    val controlSetId: String?,
    val controlSourceId: String?,
    val uncertaintyM: Double?,
    val uncertaintyBasis: String?,
    val flags: List<String>,
    val fallback: JsonValue?
) {
}

class Ranges internal constructor(
    val mn: Double?,
    val gt: Double?,
    val dhq: Double?,
    val dlq: Double?
) {
}

class Fallback internal constructor(
    val reason: FallbackReason,
    val basis: String,
    val otcFinding: String,
    val preferredSetId: String?,
    val raw: JsonValue
) {
}

class SourceRecord internal constructor(
    val source: String,
    val sourceVersion: String,
    val sourceRecordId: String,
    val role: SourceRole,
    val disposition: SourceDisposition,
    val detail: String,
    val licenceId: String?,
    val upstreamLicenceId: String?,
    val publishedSetIds: List<String>,
    val provenance: JsonValue,
    val originalMetadata: JsonValue,
    val originalHarmonics: JsonValue?,
    val licence: Licence?,
    val upstreamLicence: Licence?,
    val raw: JsonValue
) {
}

class HistoricalOffsetVintage internal constructor(
    val publicationYear: Double,
    val sourceLifecycle: String,
    val removalEvents: JsonValue,
    val currentValidity: String,
    val currentAccuracy: String,
    val reference2020Equivalence: String,
    val reference2020EquivalenceSha256: String?
) {
}

class HistoricalOffsetProvenance internal constructor(
    val sourceManifestSha256: String,
    val inputSha256: List<String>,
    val book: String,
    val annualTableRow: Double,
    val printedPage: Double,
    val pdfPage: Double,
    val rawRowText: String,
    val rawValuesJson: String,
    val idCrosswalk: JsonValue,
    val referenceBinding: JsonValue,
    val acceptanceReportSha256: String
) {
}

class DatumPredictionBinding internal constructor(
    val chartDatum: String?,
    val status: String,
    val limitations: List<String>
) {
}

class DatumDeclaration internal constructor(
    val scope: String,
    val setId: String?,
    val source: String?,
    val sourceRecordId: String?,
    val sourceVersion: String?,
    val disposition: String?,
    val licenceId: String?,
    val upstreamLicenceId: String?,
    val publishedSetIds: List<String>,
    val fieldPath: String,
    val candidate: JsonValue?,
    val provenance: JsonValue?
) {
}

class DatumAlternativePath internal constructor(
    val kind: String,
    val setId: String?,
    val offsetId: String?,
    val referenceStationId: String?,
    val chartDatum: String?,
    val datum: JsonValue?,
    val qualifications: List<JsonValue>
) {
}

class DatumSources internal constructor(
    val stationId: String,
    val selectedSetId: String?,
    val predictionBinding: DatumPredictionBinding,
    val declarations: List<DatumDeclaration>,
    val alternativePaths: List<DatumAlternativePath>
) {
}

sealed class DatumsResult private constructor() {
    class One internal constructor(val info: DatumInfo?) : DatumsResult()
    class All internal constructor(val infos: List<DatumInfo>) : DatumsResult()
}
