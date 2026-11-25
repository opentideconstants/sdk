package org.opentideconstants

import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset

/** Constructs immutable public station models from a validated source row. */
internal object StationMaterializer {
    fun materialize(row: JsonValue.Object, conventions: List<Convention>, licences: List<Licence>, kind: Kind?, recommended: String?): Station {
        val id = row["station_id"].requiredText()
        val conventionById = conventions.associateBy { it.conventionId }
        val licenceById = licences.associateBy { it.licenceId }
        val validations = row["validation"].optionalArray().map(::validation)
        val sets = row["constant_sets"].optionalArray().map { value ->
            val setId = value["set_id"].requiredText()
            val convention = conventionById[value["convention_id"].requiredText()]
                ?: throw InvalidReleaseException("set convention unresolved")
            val licence = licenceById[value["licence_id"].requiredText()]
                ?: throw InvalidReleaseException("set licence unresolved")
            constantSet(value, convention, licence, setId == recommended,
                validations.filter { it.setId == setId }.sortedWith { left, right ->
                    (left.window ?: "").compareTo(right.window ?: "")
                })
        }.sortedWith { left, right ->
            val recommendedOrder = right.isRecommended.compareTo(left.isRecommended)
            if (recommendedOrder != 0) recommendedOrder else left.setId.compareTo(right.setId)
        }
        val type = stationType(row["type"].optionalText())
        val status = row["status"].optionalText()?.let(::stationStatus) ?: StationStatus.ACTIVE
        val aliases = if (row["aliases"] === JsonValue.Null) emptyMap() else row["aliases"].objectValue().values.mapValues { (_, value) ->
            immutableList(if (value is JsonValue.Text) listOf(value.value) else value.arrayValue().map { it.requiredText() })
        }
        val sources = row["source_records"].optionalArray().map { source -> sourceRecord(source, licenceById) }
        val offsets = row["subordinate_offsets"].nullable()?.let { offsets(it, stationId = id) }
        val alternatives = row["subordinate_offset_alternatives"].optionalArray().map { alternative ->
            offsets(alternative["offsets"], explicitId = alternative["offset_id"].optionalText())
        }
        return Station(id, row["name"].optionalText(), row["country"].optionalText(),
            row["lat"].optionalNumber() ?: throw InvalidReleaseException("station latitude missing"),
            row["lon"].optionalNumber() ?: throw InvalidReleaseException("station longitude missing"),
            type, kind, row["timezone"].optionalText(), immutableMap(aliases), status,
            type == StationType.REFERENCE, type == StationType.SUBORDINATE, kind == Kind.TIDE, kind == Kind.CURRENT,
            sets.firstOrNull { it.isRecommended }, offsets, immutableList(validations), row,
            (row["recommended_is_fallback"] as? JsonValue.Bool)?.value, immutableList(alternatives), immutableList(sources), sets)
    }

    private fun constantSet(raw: JsonValue, convention: Convention, licence: Licence, recommended: Boolean, validation: List<Validation>): ConstantSet {
        val span = raw["record_span"].nullable()?.let { RecordSpan(time(it["start"]), time(it["end"]), integer(it["good_samples"])) }
        val datum = raw["datum"].nullable()?.let { Datum(it["msl_offset_m"].optionalNumber(), it["named"].nullable() ?: JsonValue.Object(emptyMap())) }
        val timeBase = raw["time_base"].nullable()?.let {
            val correction = it["correction"].nullable()?.let { c -> JsonValue.Object(mapOf("from" to c["from"], "to" to c["to"])) }
            val evidence = it["evidence"].optionalArray().map { e ->
                JsonValue.Object(listOf("comparator_kind", "comparator_id", "distance_km", "lag_min", "detail").associateWith { key -> e[key] })
            }
            TimeBase(it["code"].optionalText()?.let(::timeBaseCode), it["reason"].optionalText(), it["declared"].optionalText(),
                it["published"].optionalText(), correction, strings(it["months_dropped"]), it["decided_in"].optionalText(),
                it["decided_build_commit"].optionalText(), JsonValue.Array(evidence))
        }
        val p = raw["provenance"]
        val build = p["build"].nullable()?.let { ProvenanceBuild(it["build_commit"].optionalText(), time(it["built_at"]), time(it["fetched_at"]), it["run_id"].optionalText(), it["tool_versions"].nullable()) }
        val provenance = Provenance(p["adapter_version"].optionalText(), if (p["input_sha256"] === JsonValue.Null) null else strings(p["input_sha256"]),
            p["selection_reason"].optionalText(), p["decision"].nullable(), build, p["carried_from_release"].optionalText(), p)
        val constituents = raw["constituents"].optionalArray().map { c ->
            Constituent(c["name"].optionalText() ?: "", c["source_name"].optionalText(), c["doodson"].optionalText(),
                c["speed_deg_per_hour"].optionalNumber() ?: Double.NaN, c["amplitude_m"].optionalNumber() ?: Double.NaN,
                c["phase_deg"].optionalNumber() ?: Double.NaN, c["amp_uncertainty_m"].optionalNumber(),
                c["phase_uncertainty_deg"].optionalNumber(), c["kept_reason"].optionalText(), c)
        }
        return ConstantSet(raw["set_id"].requiredText(), raw["source"].optionalText(), sourceType(raw["source_type"].optionalText()),
            quantity(raw["quantity"].optionalText()), raw["source_record_id"].optionalText(), raw["source_version"].optionalText(),
            span, datum, qcStatus(raw["qc_status"].optionalText()), flags(raw["qc_flags"]),
            immutableList(raw["dropped_constituents"].optionalArray().map { DroppedConstituent(it["name"].optionalText(), it["dropped_reason"].optionalText()?.let(::droppedReason), it["detail"].optionalText()) }),
            timeBase, recommended, convention, licence, provenance, immutableList(validation), immutableList(constituents), raw, fallback(raw["fallback"]))
    }

    private fun sourceRecord(raw: JsonValue, licences: Map<String, Licence>): SourceRecord {
        val licenceId = raw["licence_id"].optionalText()
        val upstreamId = raw["upstream_licence_id"].optionalText()
        return SourceRecord(raw["source"].requiredText(), raw["source_version"].requiredText(), raw["source_record_id"].requiredText(),
            sourceRole(raw["role"].requiredText()), disposition(raw["disposition"].requiredText()), raw["detail"].optionalText() ?: "",
            licenceId, upstreamId, strings(raw["published_set_ids"]), raw["provenance"],
            raw["original_metadata"].nullable() ?: JsonValue.Object(emptyMap()), raw["original_harmonics"].nullable(),
            licenceId?.let { licences[it] ?: throw InvalidReleaseException("source licence unresolved") },
            upstreamId?.let { licences[it] ?: throw InvalidReleaseException("source upstream licence unresolved") }, raw)
    }

    private fun offsets(raw: JsonValue, stationId: String? = null, explicitId: String? = null): SubordinateOffsets {
        val reference = raw["reference_station_id"].optionalText() ?: ""
        val intrinsic = raw["offset_id"].optionalText()
        val routing = explicitId ?: intrinsic ?: if (stationId != null && reference.isNotEmpty()) "$stationId/subordinate-offsets/$reference" else null
        val vintage = if (intrinsic == null) null else raw["vintage"].nullable()?.let { v ->
            HistoricalOffsetVintage(v["publication_year"].optionalNumber() ?: Double.NaN, v["source_lifecycle"].optionalText() ?: "",
                v["removal_events"], v["current_validity"].optionalText() ?: "", v["current_accuracy"].optionalText() ?: "",
                v["reference_2020_equivalence"].optionalText() ?: "", v["reference_2020_equivalence_sha256"].optionalText())
        }
        val provenance = if (intrinsic == null) null else raw["provenance"].nullable()?.let { p ->
            HistoricalOffsetProvenance(p["source_manifest_sha256"].optionalText() ?: "", strings(p["input_sha256"]), p["book"].optionalText() ?: "",
                p["annual_table_row"].optionalNumber() ?: Double.NaN, p["printed_page"].optionalNumber() ?: Double.NaN,
                p["pdf_page"].optionalNumber() ?: Double.NaN, p["raw_row_text"].optionalText() ?: "", p["raw_values_json"].optionalText() ?: "",
                p["id_crosswalk"], p["reference_binding"], p["acceptance_report_sha256"].optionalText() ?: "")
        }
        return SubordinateOffsets(reference, raw["time_offset_high_min"].optionalNumber(), raw["time_offset_low_min"].optionalNumber(),
            raw["height_offset_high"].optionalNumber(), raw["height_offset_low"].optionalNumber(), heightType(raw["height_adjusted_type"].optionalText()),
            raw["licence_id"].optionalText(), routing, raw["source"].optionalText(), raw["source_type"].optionalText()?.let(::sourceType),
            raw["source_version"].optionalText(), raw["source_record_id"].optionalText(), raw["qc_status"].optionalText()?.let(::qcStatus),
            flags(raw["qc_flags"]), fallback(raw["fallback"]), vintage, provenance)
    }

    private fun validation(v: JsonValue): Validation {
        val previous = v["previous_release"].nullable()?.objectValue()?.let { value ->
            val fields = value.values.toMutableMap()
            for (key in listOf("time_mae_min", "time_p95_min", "time_bias_min", "height_mae_m", "range_error_m", "missed_events", "extra_events")) {
                val previousValue = fields[key]
                if (previousValue !is JsonValue.Integer && (previousValue !is JsonValue.Number || !previousValue.value.isFinite())) {
                    fields[key] = JsonValue.Null
                }
            }
            JsonValue.Object(fields)
        }
        return Validation(v["set_id"].optionalText(), v["reference_source"].optionalText(), v["reference_station"].optionalText(),
            v["reference_distance_km"].optionalNumber(), v["window"].optionalText(), v["time_mae_min"].optionalNumber() ?: Double.NaN,
            v["time_p95_min"].optionalNumber(), v["time_bias_min"].optionalNumber(), v["height_mae_m"].optionalNumber() ?: Double.NaN,
            v["range_error_m"].optionalNumber(), integer(v["missed_events"]), integer(v["extra_events"]), previous)
    }

    private fun fallback(raw: JsonValue): Fallback? = raw.nullable()?.let {
        Fallback(fallbackReason(it["reason"].optionalText()), it["basis"].optionalText() ?: "", it["otc_finding"].optionalText() ?: "", it["preferred_set_id"].optionalText(), it)
    }
    private fun flags(value: JsonValue): List<QcFlag> = immutableList(value.optionalArray().map {
        QcFlag(it["flag"].optionalText()?.let(::flagName), it["reason"].optionalText(), it["values"].nullable())
    })
    private fun strings(value: JsonValue): List<String> = immutableList(value.optionalArray().map { it.requiredText() })
    private fun integer(value: JsonValue): Long? = when (value) { JsonValue.Null -> null; is JsonValue.Integer -> value.value; else -> throw InvalidReleaseException("expected integer") }
    private fun time(value: JsonValue): Instant? {
        val text = value.optionalText() ?: return null
        return try { OffsetDateTime.parse(text).toInstant() } catch (_: Exception) {
            try { LocalDateTime.parse(text).toInstant(ZoneOffset.UTC) } catch (error: Exception) { throw InvalidReleaseException("invalid time", cause = error) }
        }
    }
    private fun stationType(v: String?) = StationType.entries.firstOrNull { it.value == v } ?: StationType.OTHER
    private fun stationStatus(v: String?) = StationStatus.entries.firstOrNull { it.value == v } ?: StationStatus.OTHER
    private fun sourceType(v: String?) = SourceType.entries.firstOrNull { it.value == v } ?: SourceType.OTHER
    private fun quantity(v: String?) = Quantity.entries.firstOrNull { it.value == v } ?: Quantity.OTHER
    private fun qcStatus(v: String?) = QcStatus.entries.firstOrNull { it.value == v } ?: QcStatus.OTHER
    private fun timeBaseCode(v: String?) = TimeBaseCode.entries.firstOrNull { it.value == v } ?: TimeBaseCode.OTHER
    private fun droppedReason(v: String?) = DroppedReason.entries.firstOrNull { it.value == v } ?: DroppedReason.OTHER
    private fun flagName(v: String?) = QcFlagName.entries.firstOrNull { it.value == v } ?: QcFlagName.OTHER
    private fun fallbackReason(v: String?) = FallbackReason.entries.firstOrNull { it.value == v } ?: FallbackReason.OTHER
    private fun sourceRole(v: String?) = SourceRole.entries.firstOrNull { it.value == v } ?: SourceRole.OTHER
    private fun disposition(v: String?) = SourceDisposition.entries.firstOrNull { it.value == v } ?: SourceDisposition.OTHER
    private fun heightType(v: String?) = HeightAdjustedType.entries.firstOrNull { it.value == v } ?: HeightAdjustedType.OTHER
}
