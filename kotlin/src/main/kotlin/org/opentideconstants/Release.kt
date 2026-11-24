// Generated from conformance/api.json.
@file:Suppress("UNUSED_PARAMETER")

package org.opentideconstants

import java.time.Instant
import java.time.ZonedDateTime

class Release internal constructor(
    val datestamp: String,
    created: Instant?,
    val formatVersion: String,
    val zenodoVersionDoi: String?,
    val conceptDoi: String?,
    val sourceVersions: Map<String, String>,
    val buildCommit: String?,
    val changelogUrl: String?,
    val files: List<FileInfo>,
    val conventions: List<Convention>,
    val licences: List<Licence>,
    val constituentNames: List<String>,
    val stats: Stats,
    val stationCount: Int,
    val tombstoneCount: Int,
    val citation: String,
    val historicalOffsetsPolicy: String
) {
    val created: Instant? = created?.let { Instant.ofEpochSecond(it.epochSecond) }
    fun convention(conventionId: String): Convention? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun licence(licenceId: String): Licence? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun station(stationId: String): Station? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun requireStation(stationId: String): Station = throw UnsupportedOperationException("SDK operation is not implemented")

    fun tombstone(stationId: String): Tombstone? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun stationByAlias(system: String, aliasId: String): Station? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun stations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun iterStations(country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Iterator<Station> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun search(name: String, limit: Long? = null, match: String? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun bbox(south: Double, west: Double, north: Double, east: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Station> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun near(lat: Double, lon: Double, radiusKm: Double, limit: Long? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): List<Nearby> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun nearest(lat: Double, lon: Double, maxKm: Double? = null, country: String? = null, type: String? = null, kind: String? = null, source: String? = null, sourceType: String? = null, includeFlagged: Boolean = false, includeFallback: Boolean = false): Nearby? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun referenceStation(station: Station): Station? = throw UnsupportedOperationException("SDK operation is not implemented")

    fun subordinatesOf(station: Station): List<Station> = throw UnsupportedOperationException("SDK operation is not implemented")

    fun attribution(stations: List<Station>? = null): String = throw UnsupportedOperationException("SDK operation is not implemented")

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
