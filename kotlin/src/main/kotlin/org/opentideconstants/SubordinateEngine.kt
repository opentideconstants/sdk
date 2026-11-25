package org.opentideconstants

import java.time.Instant
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max

/** Offset calculations after the caller has selected and authenticated the reference. */
internal object SubordinateEngine {
    private const val historicalNote = "OTC historical-offset calculation using NOAA2020 parameters; retired NOAA profile; current validity unestablished; current accuracy unverified."
    private data class TideContext(val total: HarmonicSum, val tableId: String, val method: PredictionMethod,
        val subordinateTerm: Double, val datumName: String?, val datumKind: String?, val datumUncertainty: Double?)
    private data class CurrentCandidate(val time: Double, val kind: CurrentEventType, val value: Double, val direction: Double?)

    fun extremes(release: Release, station: Station, offsets: JsonValue, reference: Station, constants: ConstantSet,
        start: Instant, stop: Instant, datum: String?, units: String, selection: DatumFoundation.ProfileSelection? = null): ExtremeList {
        release.checkOpen()
        heightUnits(units)
        val (a, b) = window(start, stop)
        val context = tideContext(release, station, offsets, reference, constants, datum)
        val result = if (context.method == PredictionMethod.FOLDED_OFFSETS || a == b) {
            harmonicEvents(context.total, a.toDouble(), b.toDouble())
        } else {
            val high = offsets["time_offset_high_min"].optionalNumber() ?: 0.0
            val low = offsets["time_offset_low_min"].optionalNumber() ?: 0.0
            val margin = max(120.0, max(abs(high), abs(low)) + 60.0) * 60.0
            val adjusted = harmonicEvents(context.total, a - margin, b + margin).map { event ->
                val time = event.time + (offsets["time_offset_${event.kind}_min"].optionalNumber() ?: 0.0) * 60.0
                val height = offsets["height_offset_${event.kind}"].optionalNumber()
                val value = if (offsets["height_adjusted_type"].optionalText() == "R") event.value * (height ?: 1.0)
                    else event.value + (height ?: 0.0)
                HarmonicEvent(time, event.kind, value + context.subordinateTerm)
            }.toMutableList()
            adjusted.sortWith(java.util.Comparator { x, y -> floor(x.time + 0.5).compareTo(floor(y.time + 0.5)) })
            adjusted
        }
        val items = result.filter { a <= floor(it.time + 0.5) && floor(it.time + 0.5) < b }.map {
            Extreme(Instant.ofEpochSecond(floor(it.time + 0.5).toLong()),
                if (it.kind == "high") ExtremeType.HIGH else ExtremeType.LOW, it.value, null, null, units, height(it.value, units))
        }
        val preserved = selection?.offsetId != null && offsets["offset_id"] === JsonValue.Null
        val historical = offsets["offset_id"] !== JsonValue.Null
        val vintage = offsets["vintage"]
        val source = if (preserved) offsets["source"].optionalText()?.takeIf { it.isNotEmpty() } ?: constants.source else constants.source
        return ExtremeList(selection?.requested, selection?.effective, selection?.selectionStatus, selection?.selectionEvidence,
            source, immutableList(items), station.stationId, station.timezone, context.method, if (preserved || historical) null else constants.setId,
            constants.convention.conventionId, context.tableId, reference.stationId, null, datum, context.datumName,
            context.datumKind, context.datumUncertainty, null, null, release.datestamp, "otc-predict-1",
            offsets["offset_id"].optionalText() ?: selection?.offsetId,
            if (preserved) null else offsets["source"].optionalText(), if (preserved) null else offsets["source_version"].optionalText(),
            historical, vintage["current_validity"].optionalText(), vintage["current_accuracy"].optionalText(),
            if (preserved || historical) constants.setId else null, if (preserved || historical) constants.sourceVersion else null,
            vintage["reference_2020_equivalence"].optionalText(), if (historical) historicalNote else null, units)
    }

    fun heights(release: Release, station: Station, offsets: JsonValue, reference: Station, constants: ConstantSet,
        times: List<Instant>, datum: String?, units: String, selection: DatumFoundation.ProfileSelection? = null): HeightSeries {
        release.checkOpen()
        heightUnits(units)
        val seconds = times.map(::instant)
        val context = tideContext(release, station, offsets, reference, constants, datum)
        if (context.method != PredictionMethod.FOLDED_OFFSETS) throw ExtremesOnlyException("high and low water offsets differ, so the station has no exact curve")
        val items = seconds.map {
            val value = context.total.value(it.toDouble())
            HeightPoint(Instant.ofEpochSecond(it), value, null, null, units, height(value, units))
        }
        val preserved = selection?.offsetId != null && offsets["offset_id"] === JsonValue.Null
        val historical = offsets["offset_id"] !== JsonValue.Null
        val vintage = offsets["vintage"]
        val source = if (preserved) offsets["source"].optionalText()?.takeIf { it.isNotEmpty() } ?: constants.source else constants.source
        return HeightSeries(selection?.requested, selection?.effective, selection?.selectionStatus, selection?.selectionEvidence,
            source, immutableList(items), station.stationId, station.timezone, context.method, if (preserved || historical) null else constants.setId,
            constants.convention.conventionId, context.tableId, reference.stationId, null, datum, context.datumName,
            context.datumKind, context.datumUncertainty, null, null, release.datestamp, "otc-predict-1",
            offsets["offset_id"].optionalText() ?: selection?.offsetId,
            if (preserved) null else offsets["source"].optionalText(), if (preserved) null else offsets["source_version"].optionalText(),
            historical, vintage["current_validity"].optionalText(), vintage["current_accuracy"].optionalText(),
            if (preserved || historical) constants.setId else null, if (preserved || historical) constants.sourceVersion else null,
            vintage["reference_2020_equivalence"].optionalText(), if (historical) historicalNote else null, units)
    }

    fun currentEvents(release: Release, station: Station, offsets: JsonValue, reference: Station, constants: ConstantSet,
        start: Instant, stop: Instant, units: String, selection: DatumFoundation.ProfileSelection? = null): CurrentEventList {
        release.checkOpen()
        if (units != "m/s" && units != "knots") throw InvalidArgumentException("unsupported prediction units")
        val (a, b) = window(start, stop)
        referenceCheck(offsets, reference, constants, Quantity.CURRENT)
        if (constants.raw["astronomy_correction"] !== JsonValue.Null) throw UnsupportedException("daily current astronomy is not implemented")
        val (tableId, table) = table(release, constants)
        val referenceBin = (offsets["reference_bin"] as? JsonValue.Integer)?.value
        val bin = (offsets["bin"] as? JsonValue.Integer)?.value
        val row = constants.raw["current_bins"].optionalArray().firstOrNull { (it["bin"] as? JsonValue.Integer)?.value == referenceBin }
            ?: throw BinNotFoundException("reference bin is not available")
        val azimuth = row["azimuth_deg"].optionalNumber() ?: 0.0
        val flood = row["mean_flood_dir_deg"].optionalNumber()
        val sigma = if (flood == null || cos((azimuth - flood) * Math.PI / 180.0) >= 0) 1.0 else -1.0
        val total = HarmonicSum(table, row["constituents"].arrayValue(), amplitude = "major_amplitude_ms", phase = "major_phase_deg",
            mean = sigma * (row["mean_major_ms"].optionalNumber() ?: 0.0), multiplier = sigma)
        val kinds = listOf(CurrentEventType.MAX_FLOOD, CurrentEventType.MAX_EBB, CurrentEventType.SLACK_BEFORE_FLOOD, CurrentEventType.SLACK_BEFORE_EBB)
        val kept = kinds.filter { type -> offsets["time_adj_${type.value}_min"].optionalNumber() != null &&
            (type.value.startsWith("slack") || offsets[if (type == CurrentEventType.MAX_FLOOD) "flood_amp_ratio" else "ebb_amp_ratio"].optionalNumber() != null) }
        val omitted = kinds.filter { it !in kept }
        val margin = max(120.0, (kept.maxOfOrNull { abs(offsets["time_adj_${it.value}_min"].optionalNumber()!!) } ?: 0.0) + 60.0) * 60.0
        val original = mutableListOf<CurrentCandidate>()
        if (a != b) {
            for (event in harmonicEvents(total, a - margin, b + margin)) {
                if (event.kind == "high" && event.value > 0) original.add(CurrentCandidate(event.time, CurrentEventType.MAX_FLOOD, event.value, null))
                if (event.kind == "low" && event.value < 0) original.add(CurrentCandidate(event.time, CurrentEventType.MAX_EBB, event.value, null))
            }
            for (event in harmonicEvents(total, a - margin, b + margin, slack = true)) {
                original.add(CurrentCandidate(event.time, if (event.kind == "slack_before_ebb") CurrentEventType.SLACK_BEFORE_EBB else CurrentEventType.SLACK_BEFORE_FLOOD, 0.0, null))
            }
        }
        original.sortWith(java.util.Comparator { x, y -> x.time.compareTo(y.time) })
        val shifted = original.filter { it.kind in kept }.map { event ->
            val isFlood = event.kind == CurrentEventType.MAX_FLOOD
            val maximum = isFlood || event.kind == CurrentEventType.MAX_EBB
            val value = if (maximum) event.value * offsets[if (isFlood) "flood_amp_ratio" else "ebb_amp_ratio"].optionalNumber()!! else 0.0
            val direction = if (maximum) offsets[if (isFlood) "mean_flood_dir_deg" else "mean_ebb_dir_deg"].optionalNumber() else null
            CurrentCandidate(event.time + offsets["time_adj_${event.kind.value}_min"].optionalNumber()!! * 60.0, event.kind, value, direction)
        }.toMutableList()
        shifted.sortWith(java.util.Comparator { x, y -> floor(x.time + 0.5).compareTo(floor(y.time + 0.5)) })
        val items = shifted.filter { a <= floor(it.time + 0.5) && floor(it.time + 0.5) < b }.map {
            CurrentEvent(Instant.ofEpochSecond(floor(it.time + 0.5).toLong()), it.kind, it.value, it.direction, null, null,
                units, if (units == "knots") it.value / (1852.0 / 3600.0) else it.value)
        }
        return CurrentEventList(selection?.requested, selection?.effective, selection?.selectionStatus, selection?.selectionEvidence,
            constants.source, immutableList(items), station.stationId, station.timezone, PredictionMethod.OFFSETS, constants.setId,
            constants.convention.conventionId, tableId, reference.stationId, referenceBin, null, null, null, null,
            bin, immutableList(omitted), null, null, release.datestamp, "otc-predict-1", units)
    }

    private fun tideContext(release: Release, station: Station, offsets: JsonValue, reference: Station,
        constants: ConstantSet, requested: String?): TideContext {
        referenceCheck(offsets, reference, constants, Quantity.WATER_LEVEL)
        val historicalChart = offsets["offset_id"] !== JsonValue.Null && requested == null
        val referenceDatum = constants.raw["datum"]
        val existingChart = referenceDatum["chart_datum"].optionalText()?.let { chart ->
            referenceDatum["basis"][chart]["kind"].optionalText() == "published" &&
                referenceDatum["msl_offset_m"].optionalNumber() != null && referenceDatum["named"][chart].optionalNumber() != null
        } == true
        if (!historicalChart && !existingChart && DatumFoundation.datumSources(release, reference, constants, constants.setId).declarations.any { it.fieldPath.contains("retained_datums") }) {
            throw UnsupportedException("retained datum enrichment is not implemented")
        }
        val excluded = setOf("mn", "gt", "dhq", "dlq", "hwi", "lwi")
        val named = (offsets["datum"]["named"] as? JsonValue.Object)?.values ?: emptyMap()
        val pending = station.sourceRecords.any { source ->
            source.raw["retained_datums"].optionalArray().any { candidate ->
                candidate["kind"].optionalText() == "computed" && candidate["units"].optionalText() == "m" &&
                    candidate["source_record_id"].optionalText() == source.raw["source_record_id"].optionalText() &&
                    ((candidate["values"] as? JsonValue.Object)?.values ?: emptyMap()).keys.any { it !in excluded && it !in named }
            }
        }
        val defaultChart = offsets["datum"]["chart_datum"].optionalText()
        val existingDefaultChart = (requested == null || requested == "chart") && defaultChart != null &&
            offsets["datum"]["named"][defaultChart].optionalNumber() != null
        if (!historicalChart && pending && !existingDefaultChart) {
            throw UnsupportedException("retained datum enrichment is not implemented")
        }
        val (tableId, table) = table(release, constants)
        val chart = referenceDatum["chart_datum"].optionalText() ?: throw DatumUnavailableException("datum is missing chart_datum", mapOf("missing" to "chart_datum"))
        if (referenceDatum["basis"][chart]["kind"].optionalText() != "published") throw DatumUnavailableException("datum is missing published chart datum", mapOf("missing" to "published chart datum"))
        val msl = referenceDatum["msl_offset_m"].optionalNumber() ?: throw DatumUnavailableException("datum is missing msl_offset_m", mapOf("missing" to "msl_offset_m"))
        val refTerm = msl - (referenceDatum["named"][chart].optionalNumber() ?: throw DatumUnavailableException("datum is missing $chart", mapOf("missing" to chart)))
        val subordinateDatum = offsets["datum"]
        val subChart = subordinateDatum["chart_datum"].optionalText()
        val datumName = if (requested == null || requested == "chart") subChart else requested
        val subTerm = if (requested == null || requested == "chart") 0.0 else {
            val named = subordinateDatum["named"][requested].optionalNumber() ?: throw DatumUnavailableException("datum is missing $requested", mapOf("missing" to requested))
            (subChart?.let { subordinateDatum["named"][it].optionalNumber() } ?: 0.0) - named
        }
        val basis = datumName?.let { subordinateDatum["basis"][it] } ?: JsonValue.Null
        val kind = offsets["height_adjusted_type"].optionalText()
        if (kind != "R" && kind != "A") throw InvalidArgumentException("height_adjusted_type $kind is not R or A")
        val identity = if (kind == "R") 1.0 else 0.0
        val high = offsets["height_offset_high"].optionalNumber() ?: identity
        val low = offsets["height_offset_low"].optionalNumber() ?: identity
        if (kind == "R" && (high <= 0 || low <= 0)) throw InvalidArgumentException("height_offset ratio must be positive")
        val highTime = offsets["time_offset_high_min"].optionalNumber() ?: 0.0
        val lowTime = offsets["time_offset_low_min"].optionalNumber() ?: 0.0
        val folded = high == low && highTime == lowTime
        val multiplier = if (folded && kind == "R") high else 1.0
        val mean = if (folded) multiplier * refTerm + (if (kind == "A") high else 0.0) + subTerm else refTerm
        val sum = HarmonicSum(table, constants.raw["constituents"].arrayValue(), mean = mean, multiplier = multiplier,
            shiftHours = if (folded) highTime / 60.0 else 0.0, daily = constants.raw["astronomy_correction"].optionalText() == "source_daily_utc_noon")
        return TideContext(sum, tableId, if (folded) PredictionMethod.FOLDED_OFFSETS else PredictionMethod.OFFSETS,
            subTerm, datumName, basis["kind"].optionalText(), basis["uncertainty_m"].optionalNumber())
    }

    private fun referenceCheck(offsets: JsonValue, reference: Station, constants: ConstantSet, quantity: Quantity) {
        if (offsets["reference_station_id"].optionalText() != reference.stationId || constants.quantity != quantity ||
            (constants.qcStatus != QcStatus.OK && constants.qcStatus != QcStatus.FLAGGED) ||
            (quantity == Quantity.WATER_LEVEL && constants.source != "noaa")) {
            throw ReferenceUnavailableException("reference ${reference.stationId} has no usable set", mapOf("reference_station_id" to reference.stationId))
        }
    }
    private fun table(release: Release, constants: ConstantSet): Pair<String, JsonValue.Object> {
        val convention = constants.convention
        if (convention.v0Model != "schureman_tcd" || convention.nodalHandling != NodalHandling.F_U_AT_PREDICTION) throw UnsupportedConventionException("unsupported convention ${convention.conventionId}")
        val id = convention.raw["astro_table_id"].optionalText() ?: ""
        val row = release.document["astro_tables"].optionalArray().firstOrNull { it["astro_table_id"].optionalText() == id }?.objectValue()
            ?: throw NoAstroTableException("release ${release.datestamp} has no astro table \"$id\"")
        return id to row
    }
    private fun instant(value: Instant): Long {
        val seconds = value.epochSecond
        if (seconds < -62135596800L || seconds >= 253402300800L) throw InvalidArgumentException("instant outside supported range")
        return seconds
    }
    private fun window(start: Instant, stop: Instant): Pair<Long, Long> {
        val a = instant(start)
        val b = instant(stop)
        if (a > b) throw InvalidArgumentException("start must not be after stop")
        return a to b
    }
    private fun heightUnits(units: String) { if (units != "meters" && units != "feet") throw InvalidArgumentException("unsupported prediction units") }
    private fun height(value: Double, units: String) = if (units == "feet") value / 0.3048 else value
}
