package org.opentideconstants

/** Datum metadata and profile routing shared by the prediction entry points. */
internal object DatumFoundation {
    /** Resolve a directly MSL-bound NOAA level without assuming a surveyed datum tie. */
    fun noaaPublishedDatum(station: JsonValue, model: JsonValue, requested: String): JsonValue? {
        fun text(value: JsonValue) = (value as? JsonValue.Text)?.value
        fun array(value: JsonValue) = (value as? JsonValue.Array)?.values ?: emptyList()
        fun objectMap(value: JsonValue) = (value as? JsonValue.Object)?.values ?: emptyMap()
        fun number(value: JsonValue): Double? = when (value) {
            is JsonValue.Integer -> value.value.toDouble()
            is JsonValue.Number -> value.value
            else -> null
        }
        fun hash(value: JsonValue) = text(value)?.matches(Regex("[0-9a-f]{64}")) == true
        fun sha(bytes: ByteArray) = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val heights = setOf("stnd", "navd88", "vivd09", "msl", "mhhw", "mhw", "mtl", "dtl", "mlw", "mllw", "hat", "lat", "mhwn", "mlwn", "mhws", "mlws")
        if (requested != "stnd" || requested !in heights || text(model["quantity"]) != "water_level") return null
        val raw = model["datum"]
        val fields = objectMap(raw).toMutableMap()
        val named = objectMap(raw["named"]).toMutableMap()
        val basis = objectMap(raw["basis"]).toMutableMap()
        if (named.containsKey(requested)) return null
        val sources = array(station["source_records"])
        // Current-epoch and model-aligned candidates take precedence in the reference.
        // Defer any possible competing declaration until those routes are implemented.
        if (sources.any { source -> array(source["retained_datums"]).any { candidate ->
            text(source["source"]) == "noaa" && text(candidate["kind"]) == "published" &&
                objectMap(candidate["values"]).keys.any { it.lowercase() == requested } &&
                text(candidate["input_binding"]["source_resource"]) != "supersededdatums"
        } }) return null
        // Earlier reference stages may bind this level; do not override them.
        if (sources.any { source -> array(source["retained_datums"]).any { candidate ->
            val kind = text(candidate["kind"])
            kind in listOf("computed", "observed") &&
                objectMap(candidate["values"]).keys.any { it.lowercase() == requested }
        } }) return null
        data class Candidate(val value: Double, val basis: JsonValue)
        val current = mutableListOf<Candidate>()
        val superseded = mutableListOf<Candidate>()
        val endpoint = "https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/"
        sources.forEach sourceLoop@{ source ->
            val id = text(source["source_record_id"]) ?: return@sourceLoop
            if (text(source["source"]) != "noaa" || id.isEmpty() || id.any { it !in '0'..'9' }) return@sourceLoop
            val metadata = source["original_metadata"]
            array(source["retained_datums"]).forEach candidateLoop@{ candidate ->
                val binding = candidate["input_binding"]
                val frame = candidate["frame"]
                val proof = candidate["basis"]
                val old = text(binding["source_url"]) == endpoint + id + "/supersededdatums.json?units=metric"
                if (!old) return@candidateLoop
                val resource = if (old) "supersededdatums" else "datums"
                val epoch = text(proof["epoch"])?.takeIf { it.isNotEmpty() } ?: return@candidateLoop
                if (text(candidate["kind"]) != "published" || text(candidate["units"]) != "m" ||
                    text(candidate["source_record_id"]) != id || text(frame["kind"]) != "gauge_zero" ||
                    text(frame["name"]) != "STND" || text(frame["tie_status"]) != "source_declared" ||
                    !hash(binding["sha256"]) || text(binding["source_url"]) != endpoint + id + "/$resource.json?units=metric") return@candidateLoop
                val sourceMetadata = proof["source_metadata"]
                if (old && ((proof["historical"] as? JsonValue.Bool)?.value != true || text(binding["source_resource"]) != resource ||
                    text(binding["identity_station_id"]) != id || text(sourceMetadata["self"]) != endpoint + id + "/supersededdatums.json" ||
                    text(sourceMetadata["units"]) != "meters" || text(sourceMetadata["epoch"]) != epoch)) return@candidateLoop
                val values = candidate["values"]
                val sourceFields = proof["source_fields"]
                val response = metadata[resource + "_response_json"]
                val table = if (response === JsonValue.Null) {
                    if (!hash(binding["receipt_sha256"])) return@candidateLoop
                    values
                } else {
                    val bodyText = text(response) ?: return@candidateLoop
                    if (sha(bodyText.toByteArray(Charsets.UTF_8)) != text(binding["sha256"]) ||
                        text(metadata[resource + "_response_sha256"]) != text(binding["sha256"])) return@candidateLoop
                    val body = runCatching { JsonParser.parse(bodyText) }.getOrNull() as? JsonValue.Object ?: return@candidateLoop
                    if (text(body["self"]) != endpoint + id + "/$resource.json" || text(body["units"]) != "meters" || text(body["epoch"]) != epoch) return@candidateLoop
                    val rows = linkedMapOf<String, JsonValue>()
                    array(body["datums"]).forEach { row -> text(row["name"])?.let { rows[it] = row["value"] } }
                    JsonValue.Object(rows)
                }
                // Published-anchor alignment requires separate authentication and is not implemented here.
                val msl = number(table["MSL"])?.takeIf { it.isFinite() } ?: return@candidateLoop
                if (response === JsonValue.Null && number(sourceFields["MSL"]["value"]) != msl) return@candidateLoop
                val identityText = text(metadata["identity_binding_json"]) ?: "{}"
                val identity = runCatching { JsonParser.parse(identityText) }.getOrNull() ?: return@candidateLoop
                val original = identity["original_inventory_source_tuple"]
                val sameGauge = (text(model["source"]) == "noaa" && text(model["source_record_id"]) == id) ||
                    ((identity["same_gauge_asserted"] as? JsonValue.Bool)?.value == true && text(original["source"]) == "gesla" &&
                        text(model["source"]) == "gesla-fit" && listOf("source_record_id", "source_version").all { text(original[it]) == text(model[it]) })
                val flags = mutableListOf(if (old || !sameGauge) "low" else "medium", "bound via published MSL; assumes model mean = agency MSL (epoch $epoch)")
                if (old) flags.addAll(listOf("superseded NOAA epoch${epoch.replace("-", "–")}, published", "no current-epoch or current-profile tie is asserted", "never default; explicit named datum only"))
                if (!sameGauge) flags.add("different-model binding; no same-gauge or surveyed frame tie asserted")
                if (text(raw["basis"]["msl"]["epoch"]) != epoch) flags.add("model and agency MSL epochs differ or model epoch is unknown")
                val sourceKey = objectMap(values).keys.filter { it.lowercase() == requested }.singleOrNull() ?: return@candidateLoop
                if (old && requested != "stnd") return@candidateLoop
                val value = number(values[sourceKey])?.takeIf { it.isFinite() } ?: return@candidateLoop
                if (text(sourceFields[sourceKey]["name"]) != sourceKey || number(sourceFields[sourceKey]["value"]) != value || number(table[sourceKey]) != value) return@candidateLoop
                val mean = if (text(raw["zero"]) == "harmonic_mean") 0.0 else number(raw["msl_offset_m"])
                val entry = JsonValue.Object(mapOf("kind" to JsonValue.Text("published"), "method" to JsonValue.Text("published_msl_binding"),
                    "source_name" to JsonValue.Text("NOAA $id"), "epoch" to JsonValue.Text(epoch), "uncertainty_m" to JsonValue.Null,
                    "flags" to JsonValue.Array(flags.map { JsonValue.Text(it) }), "_retained" to JsonValue.Bool(true), "_retained_mean" to JsonValue.Bool(mean == null)))
                (if (old) superseded else current).add(Candidate(value - msl + (mean ?: 0.0), entry))
            }
        }
        val selected = if (current.isNotEmpty()) current else superseded
        if (selected.size != 1) return null
        named[requested] = JsonValue.Number(selected.single().value)
        basis[requested] = selected.single().basis
        fields["named"] = JsonValue.Object(named)
        fields["basis"] = JsonValue.Object(basis)
        return JsonValue.Object(fields)
    }

    /** Return a verified same-frame TICON datum view only for a newly bound named level. */
    fun ticonEffectiveDatum(stationId: String, station: JsonValue, model: JsonValue, requested: String): JsonValue? {
        if (requested != "mhhw" && requested != "mllw") return null
        val raw = model["datum"]
        if ((raw["named"] as? JsonValue.Object)?.values?.containsKey(requested) == true) return null
        // The reference applies computed and NOAA published candidates first.
        // Leave those cases unresolved until those routes are available.
        val sources = (station["source_records"] as? JsonValue.Array)?.values ?: emptyList()
        val competing = sources.any { source ->
            ((source["retained_datums"] as? JsonValue.Array)?.values ?: emptyList()).any { candidate ->
                val values = (candidate["values"] as? JsonValue.Object)?.values ?: emptyMap()
                val kind = (candidate["kind"] as? JsonValue.Text)?.value
                (kind == "computed" && values.containsKey(requested)) ||
                    ((source["source"] as? JsonValue.Text)?.value == "noaa" && kind == "published" && values.containsKey(requested.uppercase()))
            }
        }
        if (competing) return null
        val effective = ticonMsl(stationId, station, model, raw)
        val basis = effective["basis"][requested]
        if ((basis["method"] as? JsonValue.Text)?.value != "ticon_observed_msl_binding" ||
            (basis["_retained_mean"] as? JsonValue.Bool)?.value != true) return null
        val value = when (val named = effective["named"][requested]) {
            is JsonValue.Integer -> named.value.toDouble()
            is JsonValue.Number -> named.value
            else -> return null
        }
        return if (value.isFinite()) effective else null
    }

    /** Apply the reference TICON same-frame MSL binding when its source proof matches. */
    fun ticonMsl(stationId: String, station: JsonValue, model: JsonValue, raw: JsonValue): JsonValue {
        fun text(value: JsonValue) = (value as? JsonValue.Text)?.value
        fun array(value: JsonValue) = (value as? JsonValue.Array)?.values ?: emptyList()
        fun number(value: JsonValue) = when (value) {
            is JsonValue.Integer -> value.value.toDouble()
            is JsonValue.Number -> value.value
            else -> null
        }
        if (text(model["source"]) != "ticon-4" || text(model["quantity"]) != "water_level" ||
            model["datum"]["msl_offset_m"] !== JsonValue.Null || model["time_base"] !is JsonValue.Object ||
            text(model["time_base"]["published"]).isNullOrEmpty()) return raw
        fun same(a: JsonValue, b: JsonValue) = CacheJson.encode(a).contentEquals(CacheJson.encode(b))
        fun hash(value: JsonValue): Boolean = (value as? JsonValue.Text)?.value?.matches(Regex("[0-9a-f]{64}")) == true
        val fields = ((raw as? JsonValue.Object)?.values ?: emptyMap()).toMutableMap()
        val named = ((raw["named"] as? JsonValue.Object)?.values ?: emptyMap()).toMutableMap()
        val basis = ((raw["basis"] as? JsonValue.Object)?.values ?: emptyMap()).toMutableMap()
        val additions = mutableMapOf<String, MutableList<Pair<Double, JsonValue>>>()
        array(station["source_records"]).forEach { source ->
            if (text(source["source"]) != "ticon" ||
                array(source["published_set_ids"]).none { same(it, model["set_id"]) } ||
                listOf("source_record_id", "source_version", "source_model").any { !same(source[it], model[it]) }) return@forEach
            array(source["retained_datums"]).forEach candidateLoop@{ candidate ->
                val proof = candidate["input_binding"]
                if (text(candidate["kind"]) != "observed" || text(candidate["method"]) != "first_reduction" ||
                    text(candidate["units"]) != "m" || text(candidate["frame"]["kind"]) != "gauge_zero" ||
                    !same(candidate["set_id"], model["set_id"]) || !same(candidate["source_record_id"], source["source_record_id"]) ||
                    candidate["uncertainty_m"] !== JsonValue.Null || text(proof["station_id"]) != stationId ||
                    !same(proof["set_id"], model["set_id"]) || !same(proof["source_record_id"], source["source_record_id"]) ||
                    !same(proof["time_base"], model["time_base"]) || !same(proof["fit_segment"], model["fit_segment"])) return@candidateLoop
                val original = proof["original_zero"] as? JsonValue.Object ?: return@candidateLoop
                if (listOf("zero", "zero_name", "msl_offset_m").any { !original.values.containsKey(it) || original[it] !== JsonValue.Null } ||
                    listOf("member_sha256", "fit_sha256").any { !hash(proof[it]) }) return@candidateLoop
                val msl = number(candidate["values"]["msl"]) ?: return@candidateLoop
                if (!msl.isFinite()) return@candidateLoop
                val flags = listOf("low", "assumes model mean = observed MSL (TICON same-frame), not an exact tie", "never default; explicit named datum only") +
                    array(candidate["reliability"]["limitations"]).mapNotNull { (it as? JsonValue.Text)?.value }
                listOf("mhhw", "mllw").forEach levelLoop@{ key ->
                    if (named.containsKey(key)) return@levelLoop
                    val value = number(candidate["values"][key]) ?: return@levelLoop
                    if (!value.isFinite()) return@levelLoop
                    val sourceId = text(source["source_record_id"]) ?: return@levelLoop
                    val entry = JsonValue.Object(mapOf("kind" to JsonValue.Text("observed"), "method" to JsonValue.Text("ticon_observed_msl_binding"),
                        "source_name" to JsonValue.Text("TICON $sourceId"), "data_span" to candidate["window"], "uncertainty_m" to JsonValue.Null,
                        "flags" to JsonValue.Array(flags.map { JsonValue.Text(it) }), "_retained" to JsonValue.Bool(true), "_retained_mean" to JsonValue.Bool(true)))
                    additions.getOrPut(key) { mutableListOf() }.add((value - msl) to entry)
                }
            }
        }
        additions.forEach { (key, candidates) ->
            if (candidates.size == 1) { named[key] = JsonValue.Number(candidates[0].first); basis[key] = candidates[0].second }
        }
        fields["named"] = JsonValue.Object(named)
        fields["basis"] = JsonValue.Object(basis)
        return JsonValue.Object(fields)
    }
    data class ProfileSelection(
        val setId: String?,
        val requested: String?,
        val effective: String?,
        val selectionStatus: String?,
        val selectionEvidence: String?,
        val offsetId: String?
    )

    fun profileSelection(profile: String?, station: Station, setId: String?, offsetId: String?): ProfileSelection {
        if (setId != null && offsetId != null) throw InvalidArgumentException("set_id and offset_id are mutually exclusive")
        if (profile != null && profile != "observed-best" && profile != "official") {
            throw InvalidArgumentException("unknown prediction profile: $profile")
        }
        if (profile == null && (setId != null || offsetId != null)) {
            return ProfileSelection(setId, null, null, null, null, offsetId)
        }
        val resolved = profile ?: "observed-best"
        val profiles = station.raw["prediction_profiles"]
        val binding = profiles[resolved]
        val selected = if (profiles === JsonValue.Null) station.raw["recommended_set_id"].optionalText() else binding["set_id"].optionalText()
        val selectedOffset = binding["offset_id"].optionalText()
        if (profiles !== JsonValue.Null && binding === JsonValue.Null) throw InvalidReleaseException("missing prediction profile binding")
        if (setId != null && setId != selected) throw InvalidArgumentException("profile and set_id select different sets")
        if (offsetId != null && offsetId != selectedOffset) throw InvalidArgumentException("profile and offset_id select different models")
        return ProfileSelection(setId ?: if (profiles === JsonValue.Null) null else selected, resolved, resolved,
            if (profiles === JsonValue.Null) "unmeasured" else binding["selection_status"].optionalText(),
            binding["selection_evidence"].optionalText(), offsetId ?: selectedOffset)
    }

    fun datumInfo(setId: String?, raw: JsonValue): DatumInfo {
        val named = (raw["named"] as? JsonValue.Object)?.values ?: emptyMap()
        val basis = raw["basis"]
        val chartDatum = raw["chart_datum"].optionalText()
        val chart = chartDatum?.let { named[it]?.optionalNumber() }
        val levels = named.keys.sorted().map { key ->
            val b = basis[key]
            val control = b["control"]
            val value = named.getValue(key).optionalNumber() ?: throw InvalidReleaseException("expected number")
            val epoch = when (val original = b["epoch"]) {
                is JsonValue.Text -> if (original.value.isEmpty()) original else JsonValue.Object(mapOf("name" to original))
                else -> original
            }
            DatumLevel(key, value, chart?.let { value - it }, b["kind"].optionalText(), b["method"].optionalText(),
                b["source_name"].optionalText(), epoch.nullable(), b["data_span"].nullable(),
                control["station_id"].optionalText(), control["set_id"].optionalText(), control["source_id"].optionalText(),
                b["uncertainty_m"].optionalNumber(), b["uncertainty_basis"].optionalText(),
                b["flags"].optionalArray().map { it.requiredText() }, b["fallback"].nullable())
        }
        return DatumInfo(setId, raw["zero"].optionalText(), raw["zero_name"].optionalText(), chartDatum,
            raw["msl_offset_m"].optionalNumber(), levels)
    }

    fun ranges(info: DatumInfo?): Ranges {
        val levels = info?.levels?.mapNotNull { level -> level.key?.let { it to level } }?.toMap() ?: emptyMap()
        fun difference(high: String, low: String): Double? {
            val first = levels[high] ?: return null
            val second = levels[low] ?: return null
            if (first.kind == null || first.kind != second.kind || !CacheJson.encode(first.epoch ?: JsonValue.Null).contentEquals(CacheJson.encode(second.epoch ?: JsonValue.Null))) return null
            return first.valueM - second.valueM
        }
        return Ranges(difference("mhw", "mlw"), difference("mhhw", "mllw"), difference("mhhw", "mhw"), difference("mlw", "mllw"))
    }

    fun datumSources(release: Release, station: Station, selected: ConstantSet?, setId: String?): DatumSources {
        val declarations = mutableListOf<DatumDeclaration>()
        val alternatives = mutableListOf<DatumAlternativePath>()
        val sets = station.raw["constant_sets"].optionalArray().map { raw ->
            val id = raw["set_id"].optionalText() ?: throw InvalidReleaseException("raw constant set has no matching station model")
            station.constantSet(id) ?: throw InvalidReleaseException("raw constant set has no matching station model")
        }
        fun objectMap(value: JsonValue) = (value as? JsonValue.Object)?.values ?: emptyMap()
        fun same(a: JsonValue, b: JsonValue) = CacheJson.encode(a).contentEquals(CacheJson.encode(b))
        fun key(base: String, name: String) = base + "[" + CacheJson.encode(JsonValue.Text(name)).toString(Charsets.UTF_8) + "]"
        fun owner(constants: ConstantSet): Pair<Int, JsonValue>? {
            val matches = station.sourceRecords.withIndex().filter { (_, source) ->
                (mapOf("gesla" to "gesla-fit", "ticon" to "ticon-4")[source.source] ?: source.source) == constants.source &&
                    listOf("source_record_id", "source_version", "source_model").all { field ->
                        objectMap(source.raw).containsKey(field) == objectMap(constants.raw).containsKey(field) && same(source.raw[field], constants.raw[field])
                    } && source.publishedSetIds.contains(constants.setId)
            }
            return matches.singleOrNull()?.let { it.index to it.value.raw }
        }
        fun declare(candidate: JsonValue, path: String, scope: String, boundSet: String?, metadata: JsonValue) {
            if (candidate === JsonValue.Null || (setId != null && scope != "station" && !(scope == "set" && boundSet == setId))) return
            declarations.add(DatumDeclaration(scope, boundSet, metadata["source"].optionalText(), metadata["source_record_id"].optionalText(),
                metadata["source_version"].optionalText(), metadata["disposition"].optionalText(), metadata["licence_id"].optionalText(),
                metadata["upstream_licence_id"].optionalText(), metadata["published_set_ids"].optionalArray().mapNotNull { (it as? JsonValue.Text)?.value },
                path, candidate, metadata["provenance"].nullable()))
        }
        fun nonempty(value: JsonValue): Boolean = when (value) {
            JsonValue.Null -> false
            is JsonValue.Array -> value.values.isNotEmpty()
            is JsonValue.Object -> value.values.isNotEmpty()
            is JsonValue.Text -> value.value.isNotEmpty()
            else -> true
        }
        fun qualifications(route: JsonValue, path: String, sourceOwner: Pair<Int, JsonValue>?): List<JsonValue> {
            val result = mutableListOf<JsonValue>()
            fun emit(fieldPath: String, value: JsonValue) {
                val entry = JsonValue.Object(mapOf("field_path" to JsonValue.Text(fieldPath), "value" to value))
                if (result.none { same(it, entry) }) result.add(entry)
            }
            if (route["qc_status"] !== JsonValue.Null && route["qc_status"].optionalText() != "ok") emit(key(path, "qc_status"), route["qc_status"])
            if (nonempty(route["qc_flags"])) emit(key(path, "qc_flags"), route["qc_flags"])
            listOf("fallback", "vintage").forEach { if (route[it] !== JsonValue.Null) emit(key(path, it), route[it]) }
            val datum = route["datum"]
            val datumPath = key(path, "datum")
            listOf("flags", "limitations", "reliability", "fallback").forEach { if (nonempty(datum[it])) emit(key(datumPath, it), datum[it]) }
            objectMap(datum["basis"]).keys.sorted().forEach { name ->
                val basis = datum["basis"][name]
                val basisPath = key(key(datumPath, "basis"), name)
                if (basis["kind"] !== JsonValue.Null && basis["kind"].optionalText() != "published") emit(key(basisPath, "kind"), basis["kind"])
                listOf("flags", "limitations", "reliability", "fallback").forEach { if (nonempty(basis[it])) emit(key(basisPath, it), basis[it]) }
            }
            if (sourceOwner != null && sourceOwner.second["disposition"] !== JsonValue.Null && sourceOwner.second["disposition"].optionalText() != "retained") {
                emit(key("\$[\"source_records\"][${sourceOwner.first}]", "disposition"), sourceOwner.second["disposition"])
            }
            listOf("licence_id", "upstream_licence_id").forEach { field ->
                val licenceId = route[field].optionalText() ?: return@forEach
                release.document["licences"].optionalArray().forEachIndexed { index, licence ->
                    if (licence["licence_id"].optionalText() == licenceId && licence["commercial_use"] !== JsonValue.Null &&
                        (licence["commercial_use"] as? JsonValue.Bool)?.value != true) {
                        emit("\$release[\"licences\"][$index][\"commercial_use\"]", licence["commercial_use"])
                    }
                }
            }
            return result
        }
        station.sourceRecords.forEachIndexed { index, source ->
            val sourcePath = "\$[\"source_records\"][$index]"
            source.raw["retained_datums"].optionalArray().forEachIndexed { candidateIndex, candidate ->
                val id = candidate["set_id"].optionalText()
                val constants = id?.let { value -> sets.firstOrNull { it.setId == value } }
                val bound = if (!id.isNullOrEmpty() && constants != null && owner(constants)?.first == index &&
                    (!objectMap(candidate).containsKey("source_record_id") || same(candidate["source_record_id"], source.raw["source_record_id"])) &&
                    (!objectMap(candidate["input_binding"]).containsKey("set_id") || candidate["input_binding"]["set_id"].optionalText() == id)) id else null
                declare(candidate, key(sourcePath, "retained_datums") + "[$candidateIndex]", if (bound == null) "station" else "set", bound, source.raw)
            }
            val metadata = source.originalMetadata
            val base = key(sourcePath, "original_metadata")
            fun metadataDeclaration(value: JsonValue, path: String) = declare(value, path, "station", null, source.raw)
            metadataDeclaration(metadata["DATUM INFORMATION"], key(base, "DATUM INFORMATION"))
            metadataDeclaration(metadata["source_header"]["DATUM INFORMATION"], key(key(base, "source_header"), "DATUM INFORMATION"))
            val original = (metadata["original_row_json"] as? JsonValue.Text)?.value?.let { runCatching { JsonParser.parse(it) }.getOrNull() }
            if (original is JsonValue.Object) metadataDeclaration(original["DATUM INFORMATION"], key(key(base, "original_row_json") + "::json", "DATUM INFORMATION"))
            val parsedPath = key(key(base, "source_parsed_harmonics"), "station")
            listOf("datum_elevation_cm", "msl_above_datum_cm", "msl_elevation_cm").forEach { field ->
                metadataDeclaration(metadata["source_parsed_harmonics"]["station"][field], key(parsedPath, field))
            }
            val models = (metadata["harmonic_models_json"] as? JsonValue.Text)?.value?.let { runCatching { JsonParser.parse(it) }.getOrNull() } as? JsonValue.Array
            val modelPath = key(base, "harmonic_models_json") + "::json"
            models?.values?.forEachIndexed { i, model -> metadataDeclaration(model["datum"], key("$modelPath[$i]", "datum")) }
            models?.values?.forEachIndexed { i, model ->
                val path = key(key(key(key("$modelPath[$i]", "source_observations"), "declared_input"), "measurement"), "datum")
                metadataDeclaration(model["source_observations"]["declared_input"]["measurement"]["datum"], path)
            }
        }
        sets.forEachIndexed { index, constants ->
            val raw = constants.raw["datum"]
            val sourceOwner = owner(constants)
            val metadata = objectMap(constants.raw).toMutableMap()
            metadata["disposition"] = sourceOwner?.second?.get("disposition") ?: JsonValue.Null
            metadata["published_set_ids"] = sourceOwner?.second?.get("published_set_ids") ?: JsonValue.Array(emptyList())
            if (!metadata.containsKey("provenance")) metadata["provenance"] = sourceOwner?.second?.get("provenance") ?: JsonValue.Null
            val path = "\$[\"constant_sets\"][$index]"
            declare(raw, key(path, "datum"), "set", constants.setId, JsonValue.Object(metadata))
            alternatives.add(DatumAlternativePath("set", constants.setId, null, null, raw["chart_datum"].optionalText(), raw.nullable(), qualifications(constants.raw, path, sourceOwner)))
        }
        val offsets = station.raw["subordinate_offsets"]
        val routes = mutableListOf<Triple<String, String?, JsonValue>>()
        if (offsets !== JsonValue.Null) {
            val reference = offsets["reference_station_id"].optionalText()
            routes.add(Triple("\$[\"subordinate_offsets\"]", offsets["offset_id"].optionalText() ?: reference?.let { "${station.stationId}/subordinate-offsets/$it" }, offsets))
        }
        station.raw["subordinate_offset_alternatives"].optionalArray().forEachIndexed { index, wrapper ->
            routes.add(Triple("\$[\"subordinate_offset_alternatives\"][$index][\"offsets\"]", wrapper["offset_id"].optionalText(), wrapper["offsets"]))
        }
        routes.forEach { (path, identity, raw) ->
            declare(raw["datum"], key(path, "datum"), "offset", null, raw)
            alternatives.add(DatumAlternativePath("offset", null, identity, raw["reference_station_id"].optionalText(), raw["datum"]["chart_datum"].optionalText(), raw["datum"].nullable(), qualifications(raw, path, null)))
        }
        val raw = selected?.raw?.get("datum") ?: offsets["datum"]
        val chart = raw["chart_datum"].optionalText()?.takeIf { it.isNotEmpty() }
        val limitations = mutableListOf<String>()
        fun limit(value: String?) { if (!value.isNullOrEmpty() && value !in limitations) limitations.add(value) }
        fun limits(value: JsonValue) {
            listOf("flags", "limitations").forEach { field -> value[field].optionalArray().forEach { limit((it as? JsonValue.Text)?.value) } }
            value["reliability"]["limitations"].optionalArray().forEach { limit((it as? JsonValue.Text)?.value) }
            limit(value["fallback"]["reason"].optionalText())
        }
        limits(raw)
        if (chart != null) {
            val basis = raw["basis"][chart]
            if (basis["kind"].optionalText() != "published") limit(basis["kind"].optionalText())
            limits(basis)
        }
        val bound = if (selected != null) {
            chart != null && raw["named"][chart].optionalNumber()?.isFinite() == true &&
                (raw["msl_offset_m"].optionalNumber()?.isFinite() == true || raw["zero"].optionalText() == "harmonic_mean")
        } else chart != null && offsets !== JsonValue.Null && raw["zero"].optionalText() == "chart_datum"
        if (!bound && selected?.source == "fes2022" && selected.sourceType == SourceType.MODEL) limit("model_zero_not_bound_to_chart_datum")
        val binding = DatumPredictionBinding(if (bound) chart else null, if (bound) if (limitations.isEmpty()) "bound" else "qualified" else "unbound", limitations)
        return DatumSources(station.stationId, selected?.setId, binding, declarations, alternatives)
    }
}
