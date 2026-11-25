package org.opentideconstants

import java.time.Instant
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.sin

/** Primary current predictions for a selected constant set. */
internal object CurrentEngine {
    private data class Context(val row: JsonValue, val major: HarmonicSum, val minor: HarmonicSum,
        val sigma: Double, val table: JsonValue.Object, val tableId: String, val bin: Long,
        val selection: DatumFoundation.ProfileSelection)
    private data class Candidate(val time: Double, val type: CurrentEventType, val value: Double, val direction: Double?)

    fun currents(release: Release, station: Station, constants: ConstantSet, start: Instant, stop: Instant,
        stepS: Long, binNumber: Long?, units: String, selection: DatumFoundation.ProfileSelection? = null): CurrentSeries {
        release.checkOpen()
        validateUnits(units)
        val times = PredictionEngine.timeGrid(start, stop, stepS)
        val context = context(release, station, constants, binNumber, selection)
        val theta = (context.row["azimuth_deg"].optionalNumber() ?: 0.0) * Math.PI / 180.0
        val items = times.map { time ->
            val major = context.major.value(time.epochSecond.toDouble())
            val minor = context.minor.value(time.epochSecond.toDouble())
            val east = major * sin(theta) + minor * sin(theta + Math.PI / 2.0)
            val north = major * cos(theta) + minor * cos(theta + Math.PI / 2.0)
            val speed = hypot(east, north)
            val direction = if (speed < 1e-9) null else AstroMath.reducedAngle(atan2(east, north) * 180.0 / Math.PI)
            CurrentPoint(time, context.sigma * major, context.sigma * minor, speed, direction, null, null, units,
                convert(context.sigma * major, units), convert(context.sigma * minor, units), convert(speed, units))
        }
        val selected = context.selection
        return CurrentSeries(selected.requested, selected.effective, selected.selectionStatus, selected.selectionEvidence,
            constants.source, immutableList(items), station.stationId, station.timezone, PredictionMethod.HARMONIC,
            constants.setId, constants.convention.conventionId, context.tableId, null, null, null, null, null, null,
            context.bin, null, null, release.datestamp, "otc-predict-1", units)
    }

    fun events(release: Release, station: Station, constants: ConstantSet, start: Instant, stop: Instant,
        binNumber: Long?, units: String, selection: DatumFoundation.ProfileSelection? = null): CurrentEventList {
        release.checkOpen()
        validateUnits(units)
        val a = seconds(start)
        val b = seconds(stop)
        if (a > b) throw InvalidArgumentException("start must not be after stop")
        val context = context(release, station, constants, binNumber, selection)
        val signed = HarmonicSum(context.table, context.row["constituents"].arrayValue(),
            amplitude = "major_amplitude_ms", phase = "major_phase_deg",
            mean = context.sigma * (context.row["mean_major_ms"].optionalNumber() ?: 0.0), multiplier = context.sigma)
        val candidates = mutableListOf<Candidate>()
        for (event in harmonicEvents(signed, a.toDouble(), b.toDouble())) {
            if (event.kind == "high" && event.value > 0) candidates.add(Candidate(event.time, CurrentEventType.MAX_FLOOD, event.value, context.row["mean_flood_dir_deg"].optionalNumber()))
            if (event.kind == "low" && event.value < 0) candidates.add(Candidate(event.time, CurrentEventType.MAX_EBB, event.value, context.row["mean_ebb_dir_deg"].optionalNumber()))
        }
        for (event in harmonicEvents(signed, a.toDouble(), b.toDouble(), slack = true)) {
            val type = if (event.kind == "slack_before_ebb") CurrentEventType.SLACK_BEFORE_EBB else CurrentEventType.SLACK_BEFORE_FLOOD
            candidates.add(Candidate(event.time, type, 0.0, null))
        }
        candidates.sortWith(java.util.Comparator { x, y -> x.time.compareTo(y.time) })
        val items = candidates.filter { a <= floor(it.time + 0.5) && floor(it.time + 0.5) < b }.map {
            CurrentEvent(Instant.ofEpochSecond(floor(it.time + 0.5).toLong()), it.type, it.value, it.direction,
                null, null, units, convert(it.value, units))
        }
        val selected = context.selection
        return CurrentEventList(selected.requested, selected.effective, selected.selectionStatus, selected.selectionEvidence,
            constants.source, immutableList(items), station.stationId, station.timezone, PredictionMethod.HARMONIC,
            constants.setId, constants.convention.conventionId, context.tableId, null, null, null, null, null, null,
            context.bin, null, null, null, release.datestamp, "otc-predict-1", units)
    }

    private fun context(release: Release, station: Station, constants: ConstantSet, requestedBin: Long?,
        selection: DatumFoundation.ProfileSelection?): Context {
        if (requestedBin != null && requestedBin !in 1L..9007199254740991L) throw InvalidArgumentException("bin_number must be an integer from 1 to 2^53 - 1")
        if (constants.quantity != Quantity.CURRENT) throw QuantityMismatchException("current requires that quantity of constants")
        if (constants.qcStatus != QcStatus.OK && constants.qcStatus != QcStatus.FLAGGED) throw NoConstantsException("no usable constants")
        if (constants.raw["astronomy_correction"] !== JsonValue.Null) throw UnsupportedException("daily current astronomy is not implemented")
        val convention = constants.convention
        if (convention.v0Model != "schureman_tcd" || convention.nodalHandling != NodalHandling.F_U_AT_PREDICTION) {
            throw UnsupportedConventionException("unsupported convention ${convention.conventionId}")
        }
        val tableId = convention.raw["astro_table_id"].optionalText() ?: ""
        val table = release.document["astro_tables"].optionalArray()
            .firstOrNull { it["astro_table_id"].optionalText() == tableId }?.objectValue()
            ?: throw NoAstroTableException("release ${release.datestamp} has no astro table \"$tableId\"")
        val bins = constants.raw["current_bins"].optionalArray()
        val bin = requestedBin ?: (station.raw["default_current_bin"] as? JsonValue.Integer)?.value
            ?: bins.mapNotNull { (it["bin"] as? JsonValue.Integer)?.value }.minOrNull()
        val row = bins.firstOrNull { (it["bin"] as? JsonValue.Integer)?.value == bin }
            ?: throw BinNotFoundException("bin_number $bin is not available")
        val azimuth = row["azimuth_deg"].optionalNumber() ?: 0.0
        val flood = row["mean_flood_dir_deg"].optionalNumber()
        val sigma = if (flood == null || cos((azimuth - flood) * Math.PI / 180.0) >= 0) 1.0 else -1.0
        val constituents = row["constituents"].arrayValue()
        val major = HarmonicSum(table, constituents, amplitude = "major_amplitude_ms", phase = "major_phase_deg", mean = row["mean_major_ms"].optionalNumber() ?: 0.0)
        val minor = HarmonicSum(table, constituents, amplitude = "minor_amplitude_ms", phase = "minor_phase_deg", mean = row["mean_minor_ms"].optionalNumber() ?: 0.0)
        val selected = selection ?: DatumFoundation.profileSelection(null, station, null, null)
        return Context(row, major, minor, sigma, table, tableId, bin!!, selected)
    }

    private fun seconds(value: Instant): Long {
        val seconds = value.epochSecond
        if (seconds < -62135596800L || seconds >= 253402300800L) throw InvalidArgumentException("instant outside supported range")
        return seconds
    }
    private fun validateUnits(units: String) {
        if (units != "m/s" && units != "knots") throw InvalidArgumentException("unsupported prediction units")
    }
    private fun convert(value: Double, units: String): Double = if (units == "knots") value / (1852.0 / 3600.0) else value
}
