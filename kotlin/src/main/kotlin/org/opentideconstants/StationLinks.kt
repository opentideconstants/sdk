package org.opentideconstants

/** Validate relationships represented in the authenticated station index without loading station bodies. */
internal object StationLinks {
    fun validate(metadata: JsonValue.Object, entries: List<IndexEntry>, historicalOffsetsPolicy: String) {
        if (historicalOffsetsPolicy !in listOf("fallback", "exclude")) {
            throw InvalidArgumentException("invalid historical offset policy")
        }
        fun ids(key: String, field: String): Set<String> {
            val seen = mutableSetOf<String>()
            for (row in metadata[key].arrayValue()) {
                if (!seen.add(row[field].requiredText())) invalid("duplicate $field")
            }
            return seen
        }
        val conventions = ids("conventions", "convention_id")
        val licences = ids("licences", "licence_id")
        val stations = mutableSetOf<String>()
        val sets = mutableSetOf<String>()
        val aliases = mutableSetOf<Pair<String, String>>()
        val active = entries.filter { it.status == "active" }.associateBy { it.id }
        for (entry in entries) {
            if (!stations.add(entry.id)) invalid("duplicate station id")
            if (entry.status != "active") continue
            val row = entry.summary
            val localSets = mutableSetOf<String>()
            for (set in entry.sets) {
                val id = set["set_id"].requiredText()
                if (!sets.add(id)) invalid("duplicate set id")
                localSets.add(id)
                if (set["convention_id"].optionalText() !in conventions || set["licence_id"].optionalText() !in licences) {
                    invalid("set reference unresolved")
                }
            }
            row["recommended_set_id"].optionalText()?.let { if (it !in localSets) invalid("recommended set unresolved") }
            for ((system, values) in row["aliases"].objectValue().values) {
                for (alias in values.arrayValue()) if (!aliases.add(system to alias.requiredText())) invalid("duplicate alias")
            }
            fun reference(value: JsonValue, required: Boolean = false) {
                val id = value.optionalText()
                if ((required && id.isNullOrEmpty()) || (id != null && id !in active)) invalid("reference station unresolved")
            }
            fun licence(value: JsonValue) {
                value.optionalText()?.let { if (it !in licences) invalid("offset licence unresolved") }
            }
            reference(row["reference_station_id"])
            licence(row["offsets_licence_id"])
            val models = mutableSetOf<String>()
            val original = row["subordinate_offsets"]
            if (original !== JsonValue.Null) {
                HistoricalOffsets.validate(original)
                val explicit = original["offset_id"].optionalText()
                val ref = original["reference_station_id"].optionalText()
                (explicit ?: ref?.let { "${entry.id}/subordinate-offsets/$it" })?.let { models.add(it) }
            }
            if ("subordinate_offset_alternatives" in row.values) {
                val alternatives = row["subordinate_offset_alternatives"].arrayValue()
                if (alternatives.isEmpty()) invalid("empty offset alternatives")
                for (value in alternatives) {
                    val wrapper = value.objectValue()
                    if (wrapper.values.keys != setOf("offset_id", "offsets")) invalid("invalid offset alternative")
                    val id = wrapper["offset_id"].requiredText()
                    if (id.isEmpty() || id in localSets || !models.add(id)) invalid("duplicate offset identity")
                    val offsets = wrapper["offsets"]
                    HistoricalOffsets.validate(offsets)
                    reference(offsets["reference_station_id"], required = true)
                    if (offsets["height_adjusted_type"].optionalText() !in listOf("R", "A")) invalid("invalid offset height type")
                    licence(offsets["licence_id"])
                }
            }
            if ("prediction_profiles" in row.values) {
                val profiles = row["prediction_profiles"].objectValue()
                if (profiles.values.keys != setOf("observed-best", "official")) invalid("invalid prediction profiles")
                for ((name, raw) in profiles.values) {
                    val binding = raw.objectValue()
                    val key = if ("offset_id" in binding.values) "offset_id" else "set_id"
                    if (binding.values.keys - "selection_evidence" != setOf(key, "selection_status")) invalid("invalid profile binding")
                    val id = binding[key].requiredText()
                    if (id.isEmpty() || id !in if (key == "offset_id") models else localSets) invalid("profile target unresolved")
                    val evidence = binding["selection_evidence"]
                    when (binding["selection_status"].optionalText()) {
                        "measured" -> if ("selection_evidence" in binding.values && evidence.optionalText().isNullOrEmpty()) invalid("invalid profile evidence")
                        "unmeasured" -> if (evidence !== JsonValue.Null) invalid("invalid profile evidence")
                        else -> invalid("invalid profile status")
                    }
                    if (name == "observed-best" && key == "set_id" && id != row["recommended_set_id"].optionalText()) invalid("observed profile differs from recommendation")
                }
            }
        }
    }

    private fun invalid(message: String): Nothing = throw InvalidReleaseException(message)
}
