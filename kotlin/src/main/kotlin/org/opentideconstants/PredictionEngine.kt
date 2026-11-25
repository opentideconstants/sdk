package org.opentideconstants

import java.time.Instant
import kotlin.math.floor

/** Primary water-level predictions using an already selected constant set. */
internal object PredictionEngine {
    private data class DatumValue(val offset: Double, val name: String?, val kind: String?, val uncertainty: Double?)
    private data class Context(val sum: HarmonicSum, val datum: DatumValue, val tableId: String,
        val requestedProfile: String?, val resolvedProfile: String?, val selectionStatus: String?, val selectionEvidence: String?)

    fun timeGrid(start: Instant, stop: Instant, stepS: Long): List<Instant> {
        val a = instant(start)
        val b = instant(stop)
        if (a > b) throw InvalidArgumentException("start must not be after stop")
        if (stepS <= 0) throw InvalidArgumentException("step_s must be a positive integer")
        val values = mutableListOf<Instant>()
        var time = a
        while (time < b) {
            values.add(Instant.ofEpochSecond(time))
            if (time > Long.MAX_VALUE - stepS) break
            time += stepS
        }
        return values
    }

    fun heights(release: Release, station: Station, constants: ConstantSet, times: List<Instant>, datum: String?,
        units: String, requestedProfile: String? = null, selection: DatumFoundation.ProfileSelection? = null,
        monthly: MonthlyPrediction.Binding? = null): HeightSeries {
        release.checkOpen()
        validateUnits(units)
        val seconds = times.map(::instant)
        val context = context(release, station, constants, datum, requestedProfile, selection, monthly)
        val items = seconds.map { secondsValue ->
            val height = context.sum.value(secondsValue.toDouble())
            HeightPoint(Instant.ofEpochSecond(secondsValue), height, null, null, units, convert(height, units))
        }
        return HeightSeries(context.requestedProfile, context.resolvedProfile, context.selectionStatus, context.selectionEvidence,
            constants.source, immutableList(items), station.stationId, station.timezone, PredictionMethod.HARMONIC,
            constants.setId, constants.convention.conventionId, context.tableId, null, null, datum,
            context.datum.name, context.datum.kind, context.datum.uncertainty, null, null, release.datestamp,
            "otc-predict-1", monthly?.offsetId, null, null, false, null, null, null, null, null, monthly?.note, units)
    }

    fun extremes(release: Release, station: Station, constants: ConstantSet, start: Instant, stop: Instant,
        datum: String?, units: String, requestedProfile: String? = null, selection: DatumFoundation.ProfileSelection? = null,
        monthly: MonthlyPrediction.Binding? = null): ExtremeList {
        release.checkOpen()
        validateUnits(units)
        val a = instant(start)
        val b = instant(stop)
        if (a > b) throw InvalidArgumentException("start must not be after stop")
        val context = context(release, station, constants, datum, requestedProfile, selection, monthly)
        val items = harmonicEvents(context.sum, a.toDouble(), b.toDouble()).map { event ->
            Extreme(Instant.ofEpochSecond(floor(event.time + 0.5).toLong()),
                if (event.kind == "high") ExtremeType.HIGH else ExtremeType.LOW,
                event.value, null, null, units, convert(event.value, units))
        }
        return ExtremeList(context.requestedProfile, context.resolvedProfile, context.selectionStatus, context.selectionEvidence,
            constants.source, immutableList(items), station.stationId, station.timezone, PredictionMethod.HARMONIC,
            constants.setId, constants.convention.conventionId, context.tableId, null, null, datum,
            context.datum.name, context.datum.kind, context.datum.uncertainty, null, null, release.datestamp,
            "otc-predict-1", monthly?.offsetId, null, null, false, null, null, null, null, null, monthly?.note, units)
    }

    private fun context(release: Release, station: Station, constants: ConstantSet, requestedDatum: String?, profile: String?,
        selection: DatumFoundation.ProfileSelection?, monthly: MonthlyPrediction.Binding?): Context {
        if (constants.quantity != Quantity.WATER_LEVEL) throw QuantityMismatchException("water_level requires that quantity of constants")
        if (constants.qcStatus != QcStatus.OK && constants.qcStatus != QcStatus.FLAGGED) throw NoConstantsException("no usable constants")
        val correction = constants.raw["astronomy_correction"].optionalText()
        if (correction != null && correction != "source_daily_utc_noon") throw UnsupportedException("unknown daily astronomy")
        val convention = constants.convention
        if (convention.v0Model != "schureman_tcd" || convention.nodalHandling != NodalHandling.F_U_AT_PREDICTION) {
            throw UnsupportedConventionException("unsupported convention ${convention.conventionId}")
        }
        val tableId = convention.raw["astro_table_id"].optionalText() ?: ""
        val table = release.document["astro_tables"].optionalArray()
            .firstOrNull { it["astro_table_id"].optionalText() == tableId }?.objectValue()
            ?: throw NoAstroTableException("release ${release.datestamp} has no astro table \"$tableId\" for convention \"${convention.conventionId}\". Format 1.0 requires astro_tables when a convention uses f_u_at_prediction; this file was written before that revision or is invalid.")
        val retained = if (monthly == null) requestedDatum?.let {
            DatumFoundation.noaaPublishedDatum(station.raw, constants.raw, it)
                ?: DatumFoundation.ticonEffectiveDatum(station.stationId, station.raw, constants.raw, it)
        } else null
        val rawDatum = constants.raw["datum"]
        val existingKey = if (requestedDatum == "chart") rawDatum["chart_datum"].optionalText() else requestedDatum
        val existingDatum = requestedDatum == "zero" || (existingKey != null && rawDatum["named"][existingKey] !== JsonValue.Null)
        val missingChart = requestedDatum == "chart" && rawDatum["chart_datum"] === JsonValue.Null
        if (monthly == null && requestedDatum != null && requestedDatum != "mean_level" && !existingDatum && !missingChart && retained == null &&
            DatumFoundation.datumSources(release, station, constants, constants.setId).declarations.any { it.fieldPath.contains("retained_datums") }) {
            throw UnsupportedException("retained datum enrichment is not implemented")
        }
        val datum = datum(monthly?.datum ?: retained ?: constants.raw["datum"], requestedDatum)
        val selected = selection ?: DatumFoundation.profileSelection(profile, station, null, null)
        val sum = HarmonicSum(table, constants.raw["constituents"].optionalArray(), mean = datum.offset,
            daily = correction == "source_daily_utc_noon")
        return Context(sum, datum, tableId, selected.requested, selected.effective, selected.selectionStatus, selected.selectionEvidence)
    }

    private fun datum(raw: JsonValue, requested: String?): DatumValue {
        val key = requested ?: "mean_level"
        if (key == "mean_level") return DatumValue(0.0, key, null, null)
        if (raw["basis"][key]["_retained_mean"] is JsonValue.Bool && (raw["basis"][key]["_retained_mean"] as JsonValue.Bool).value) {
            val value = raw["named"][key].optionalNumber() ?: throw DatumUnavailableException("datum is missing $key", mapOf("missing" to key))
            return DatumValue(-value, key, raw["basis"][key]["kind"].optionalText(), raw["basis"][key]["uncertainty_m"].optionalNumber())
        }
        val msl = if (raw["zero"].optionalText() == "harmonic_mean") 0.0 else raw["msl_offset_m"].optionalNumber()
            ?: throw DatumUnavailableException("datum is missing msl_offset_m", mapOf("missing" to "msl_offset_m"))
        if (key == "zero") return DatumValue(msl, raw["zero_name"].optionalText() ?: raw["zero"].optionalText() ?: "unknown", null, null)
        val selected = if (key == "chart") raw["chart_datum"].optionalText()
            ?: throw DatumUnavailableException("datum is missing chart_datum", mapOf("missing" to "chart_datum")) else key
        val value = raw["named"][selected].optionalNumber()
            ?: throw DatumUnavailableException("datum is missing $selected", mapOf("missing" to selected))
        val basis = raw["basis"][selected]
        return DatumValue(msl - value, selected, basis["kind"].optionalText(), basis["uncertainty_m"].optionalNumber())
    }

    private fun instant(value: Instant): Long {
        val seconds = value.epochSecond
        if (seconds < -62135596800L || seconds >= 253402300800L) throw InvalidArgumentException("instant outside supported range")
        return seconds
    }
    private fun validateUnits(units: String) {
        if (units != "meters" && units != "feet") throw InvalidArgumentException("unsupported prediction units")
    }
    private fun convert(value: Double, units: String): Double = if (units == "feet") value / 0.3048 else value
}
