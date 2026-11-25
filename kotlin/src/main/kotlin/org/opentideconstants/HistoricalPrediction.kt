package org.opentideconstants

/** Validate a historical offset and its selected reference before prediction. */
internal object HistoricalPrediction {
    class Selection(val offsets: JsonValue.Object, val reference: JsonValue.Object, val table: JsonValue.Object)

    fun select(offsets: JsonValue, policy: String, licences: Map<String, Licence>, conventions: Map<String, Convention>,
        selectedReference: JsonValue.Object?, betterPath: Boolean, explicit: Boolean, commercialOnly: Boolean,
        tables: List<JsonValue>): Selection {
        if (policy == "exclude") {
            HistoricalOffsets.validate(offsets)
            throw HistoricalOffsetsExcludedException("historical_offsets_policy=exclude refuses historical prediction")
        }
        val selection = HistoricalOffsets.requireEligible(offsets, policy, licences, conventions, selectedReference,
            betterPath, explicit, commercialOnly)
        val reference = selection.reference
        val conventionId = reference["convention_id"].requiredText()
        val convention = conventions[conventionId] ?: throw UnsupportedConventionException("unsupported convention $conventionId")
        val correction = reference["astronomy_correction"].optionalText()
        if (correction != null && correction != "source_daily_utc_noon") throw UnsupportedException("unknown daily astronomy")
        val tableId = convention.raw["astro_table_id"].optionalText() ?: ""
        val table = tables.firstOrNull { it["astro_table_id"].optionalText() == tableId } as? JsonValue.Object
            ?: throw NoAstroTableException("no astro table \"$tableId\" for convention \"$conventionId\"")
        if (table["v0_model"].optionalText() != convention.v0Model ||
            (convention.tablesSha256 != null && table["tables_sha256"].optionalText() != convention.tablesSha256)) {
            throw UnsupportedConventionException("unsupported convention $conventionId")
        }
        AstroMath.validate(table)
        reference["constituents"].optionalArray().forEach { AstroMath.row(table, it["name"].optionalText() ?: "") }
        return Selection(selection.offsets, reference, table)
    }
}
