package org.opentideconstants.conformance

import com.google.gson.GsonBuilder
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import org.opentideconstants.Mode
import org.opentideconstants.Format
import org.opentideconstants.ReleaseInfo
import org.opentideconstants.Release
import org.opentideconstants.OnNetworkError
import org.opentideconstants.OpenTideConstants
import org.opentideconstants.OpenTideConstantsException
import org.opentideconstants.Station
import org.opentideconstants.Licence
import org.opentideconstants.JsonValue
import org.opentideconstants.Convention
import org.opentideconstants.ConstantSet
import org.opentideconstants.Validation
import org.opentideconstants.Constituent
import org.opentideconstants.Provenance
import java.io.File
import java.io.BufferedWriter
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.security.MessageDigest
import java.util.jar.JarFile
import com.google.gson.stream.JsonWriter
import kotlin.system.exitProcess

private fun hello(): JsonObject {
    val sdk = File(OpenTideConstants::class.java.protectionDomain.codeSource.location.toURI())
    require(sdk.isFile) { "the SDK must be a compiled jar" }
    val digest = MessageDigest.getInstance("SHA-256")
    sdk.inputStream().use { input ->
        val buffer = ByteArray(8192)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    val sha256 = digest.digest().joinToString("") { "%02x".format(it) }
    require(sha256 == System.getProperty("otc.sdk.sha256")) { "loaded SDK differs from the launcher artifact" }
    val rootVersion = System.getProperty("otc.sdk.version")
    require(!rootVersion.isNullOrBlank()) { "missing root VERSION binding" }
    val version = JarFile(sdk).use { jar ->
        val builtVersion = jar.manifest?.mainAttributes?.getValue("Implementation-Version")
        require(!builtVersion.isNullOrBlank()) { "missing built SDK version binding" }
        require(builtVersion == rootVersion) { "built SDK version differs from root VERSION" }
        builtVersion
    }
    return JsonObject().apply {
        add("hello", JsonObject().apply {
            addProperty("runner", "kotlin")
            addProperty("version", version)
            add("features", JsonArray().apply { listOf("fs", "fetch", "stream", "json", "eager", "station_bbox").forEach { add(it) } })
            addProperty("sdk_sha256", sha256)
            addProperty("runtime", "jvm")
            addProperty("java_version", System.getProperty("java.version"))
            addProperty("os_name", System.getProperty("os.name"))
            addProperty("os_arch", System.getProperty("os.arch"))
        })
    }
}

private var client: OpenTideConstants? = null
private val heldReleases = mutableMapOf<String, Release>()
private class RunnerInputException(message: String) : IllegalArgumentException(message)
private val gson = GsonBuilder().serializeNulls().create()

private fun json(value: JsonValue?): com.google.gson.JsonElement = when (value) {
    null, JsonValue.Null -> com.google.gson.JsonNull.INSTANCE
    is JsonValue.Bool -> com.google.gson.JsonPrimitive(value.value)
    is JsonValue.Integer -> com.google.gson.JsonPrimitive(value.value)
    is JsonValue.Number -> com.google.gson.JsonPrimitive(value.value)
    is JsonValue.Text -> com.google.gson.JsonPrimitive(value.value)
    is JsonValue.Array -> JsonArray().apply { value.values.forEach { add(json(it)) } }
    is JsonValue.Object -> JsonObject().apply { value.values.forEach { (key, child) -> add(key, json(child)) } }
}

private fun rawValue(args: JsonObject): JsonValue? {
    val objectName = optionalString(args, "object") ?: ""
    val opened = requireNotNull(client) { "not open" }
    return when (objectName) {
        "station" -> opened.station(optionalString(args, "station_id") ?: "")?.raw
        "tombstone" -> opened.tombstone(optionalString(args, "station_id") ?: "")?.raw
        "convention" -> opened.release.convention(optionalString(args, "convention_id") ?: "")?.raw
        "licence" -> opened.release.licence(optionalString(args, "licence_id") ?: "")?.raw
        "set", "constituent" -> {
            val station = opened.station(optionalString(args, "station_id") ?: "")
            val setId = optionalString(args, "set_id")
            val set = if (setId == null) station?.recommendedSet else station?.constantSet(setId)
            if (objectName == "set") set?.raw else set?.constituent(optionalString(args, "name") ?: "")?.raw
        }
        else -> throw IllegalArgumentException("raw object is not implemented")
    }
}

private fun writeJson(writer: JsonWriter, value: JsonValue?) {
    when (value) {
        null, JsonValue.Null -> writer.nullValue()
        is JsonValue.Bool -> writer.value(value.value)
        is JsonValue.Integer -> writer.value(value.value)
        is JsonValue.Number -> writer.value(value.value)
        is JsonValue.Text -> writer.value(value.value)
        is JsonValue.Array -> {
            writer.beginArray()
            value.values.forEach { writeJson(writer, it) }
            writer.endArray()
        }
        is JsonValue.Object -> {
            writer.beginObject()
            value.values.forEach { (key, child) -> writer.name(key); writeJson(writer, child) }
            writer.endObject()
        }
    }
}

private fun writeRawResponse(value: JsonValue?, output: BufferedWriter) {
    val attributes = if (java.nio.file.FileSystems.getDefault().supportedFileAttributeViews().contains("posix")) {
        arrayOf(java.nio.file.attribute.PosixFilePermissions.asFileAttribute(setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE)))
    } else emptyArray()
    val path = Files.createTempFile("otc-runner-raw-", ".json", *attributes)
    var delivered = false
    try {
        JsonWriter(Files.newBufferedWriter(path, Charsets.UTF_8)).use { writer ->
            writer.isHtmlSafe = false
            writer.serializeNulls = true
            writer.beginObject().name("ok").value(true).name("result").beginObject().name("raw")
            writeJson(writer, value)
            writer.endObject().endObject()
        }
        Files.newBufferedReader(path, Charsets.UTF_8).use { it.copyTo(output) }
        output.newLine()
        output.flush()
        delivered = true
    } finally {
        try {
            Files.deleteIfExists(path)
        } catch (error: Exception) {
            if (!delivered) throw error
            System.err.println("cannot remove temporary raw response: ${error.javaClass.simpleName}")
        }
    }
}

private fun errorField(value: Any?): com.google.gson.JsonElement = when (value) {
    is JsonValue -> json(value)
    is Map<*, *> -> JsonObject().apply { value.forEach { (key, child) -> add(key.toString(), errorField(child)) } }
    is Iterable<*> -> JsonArray().apply { value.forEach { add(errorField(it)) } }
    else -> gson.toJsonTree(value)
}

private fun releaseInfo(value: ReleaseInfo): JsonObject = JsonObject().apply {
    addProperty("datestamp", value.datestamp)
    addProperty("format_version", value.formatVersion)
    addProperty("concept_doi", value.conceptDoi)
    addProperty("zenodo_version_doi", value.zenodoVersionDoi)
    addProperty("content_sha256", value.contentSha256)
    add("files", JsonArray().apply {
        value.files.forEach { file -> add(JsonObject().apply {
            addProperty("name", file.name)
            addProperty("url", file.url)
            addProperty("size", file.size)
            addProperty("sha256", file.sha256)
        }) }
    })
}

private fun convention(value: Convention?): com.google.gson.JsonElement {
    if (value == null) return com.google.gson.JsonNull.INSTANCE
    return JsonObject().apply {
        addProperty("convention_id", value.conventionId); addProperty("phase_reference", value.phaseReference.value)
        addProperty("utc_offset_hours", value.utcOffsetHours); addProperty("v0_model", value.v0Model)
        addProperty("nodal_handling", value.nodalHandling.value); add("nodal_formula_ids", json(value.nodalFormulaIds))
        addProperty("constituent_table_version", value.constituentTableVersion); addProperty("tables_sha256", value.tablesSha256)
        add("canary", json(value.canary))
    }
}

private fun validation(value: Validation): JsonObject = JsonObject().apply {
    addProperty("set_id", value.setId); addProperty("reference_source", value.referenceSource)
    addProperty("reference_station", value.referenceStation); addProperty("reference_distance_km", value.referenceDistanceKm)
    addProperty("window", value.window); addProperty("time_mae_min", value.timeMaeMin)
    addProperty("time_p95_min", value.timeP95Min); addProperty("time_bias_min", value.timeBiasMin)
    addProperty("height_mae_m", value.heightMaeM); addProperty("range_error_m", value.rangeErrorM)
    addProperty("missed_events", value.missedEvents); addProperty("extra_events", value.extraEvents)
    add("previous_release", json(value.previousRelease))
}

private fun constituent(value: Constituent?): com.google.gson.JsonElement {
    if (value == null) return com.google.gson.JsonNull.INSTANCE
    return JsonObject().apply {
        addProperty("name", value.name); addProperty("source_name", value.sourceName); addProperty("doodson", value.doodson)
        addProperty("speed_deg_per_hour", value.speedDegPerHour); addProperty("amplitude_m", value.amplitudeM)
        addProperty("phase_deg", value.phaseDeg); addProperty("amp_uncertainty_m", value.ampUncertaintyM)
        addProperty("phase_uncertainty_deg", value.phaseUncertaintyDeg); addProperty("kept_reason", value.keptReason)
    }
}

private fun provenance(value: Provenance): JsonObject = JsonObject().apply {
    addProperty("adapter_version", value.adapterVersion); add("input_sha256", gson.toJsonTree(value.inputSha256))
    addProperty("selection_reason", value.selectionReason); add("decision", json(value.decision))
    addProperty("carried_from_release", value.carriedFromRelease)
    add("build", value.build?.let { build -> JsonObject().apply {
        addProperty("build_commit", build.buildCommit); addProperty("built_at", build.builtAt?.toString())
        addProperty("fetched_at", build.fetchedAt?.toString()); addProperty("run_id", build.runId)
        add("tool_versions", json(build.toolVersions))
    } } ?: com.google.gson.JsonNull.INSTANCE)
}

private fun constantSet(value: ConstantSet?): com.google.gson.JsonElement {
    if (value == null) return com.google.gson.JsonNull.INSTANCE
    return JsonObject().apply {
        addProperty("set_id", value.setId); addProperty("source", value.source)
        addProperty("source_type", value.sourceType.value); addProperty("quantity", value.raw.string("quantity")?.let { value.quantity.value })
        addProperty("source_record_id", value.sourceRecordId); addProperty("source_version", value.sourceVersion)
        addProperty("qc_status", value.qcStatus.value)
        add("record_span", value.recordSpan?.let { span -> JsonObject().apply {
            addProperty("start", span.start?.toString()); addProperty("end", span.end?.toString()); addProperty("good_samples", span.goodSamples)
        } } ?: com.google.gson.JsonNull.INSTANCE)
        add("datum", value.datum?.let { datum -> JsonObject().apply {
            addProperty("msl_offset_m", datum.mslOffsetM); add("named", json(datum.named))
        } } ?: com.google.gson.JsonNull.INSTANCE)
        add("qc_flags", JsonArray().apply { value.qcFlags.forEach { flag -> add(JsonObject().apply {
            addProperty("flag", flag.flag?.value); addProperty("reason", flag.reason); add("values", json(flag.values))
        }) } })
        add("dropped_constituents", JsonArray().apply { value.droppedConstituents.forEach { item -> add(JsonObject().apply {
            addProperty("name", item.name); addProperty("dropped_reason", item.droppedReason?.value); addProperty("detail", item.detail)
        }) } })
        add("time_base", value.timeBase?.let { time -> JsonObject().apply {
            addProperty("code", time.code?.value); addProperty("reason", time.reason); addProperty("declared", time.declared)
            addProperty("published", time.published); addProperty("decided_in", time.decidedIn)
            addProperty("decided_build_commit", time.decidedBuildCommit); add("correction", json(time.correction))
            add("months_dropped", gson.toJsonTree(time.monthsDropped)); add("evidence", json(time.evidence))
        } } ?: com.google.gson.JsonNull.INSTANCE)
        addProperty("is_recommended", value.isRecommended); addProperty("convention_id", value.convention.conventionId)
        addProperty("licence_id", value.licence.licenceId); addProperty("constituent_count", value.constituents.size)
        value.fallback?.let { fallback -> add("fallback", JsonObject().apply {
            addProperty("reason", fallback.reason.value); addProperty("basis", fallback.basis)
            addProperty("otc_finding", fallback.raw.string("otc_finding")); addProperty("preferred_set_id", fallback.preferredSetId)
        }) }
    }
}

private fun licence(value: Licence?): com.google.gson.JsonElement {
    if (value == null) return com.google.gson.JsonNull.INSTANCE
    return JsonObject().apply {
        addProperty("licence_id", value.licenceId)
        addProperty("spdx", value.spdx)
        addProperty("provider", value.provider)
        addProperty("citation", value.citation)
        addProperty("attribution", value.attribution)
        addProperty("url", value.url)
        addProperty("commercial_use", value.commercialUse)
        addProperty("restriction", value.restriction)
        addProperty("terms_url", value.termsUrl)
    }
}

private fun optionalString(args: JsonObject, name: String): String? {
    val value = args.get(name) ?: return null
    if (value.isJsonNull) return null
    if (!value.isJsonPrimitive || !value.asJsonPrimitive.isString) throw RunnerInputException("$name must be a string")
    return value.asString
}

private fun releaseTarget(request: JsonObject): Release {
    val name = optionalString(request, "on")
    return if (name == null) requireNotNull(client) { "not open" }.release
    else heldReleases[name] ?: throw RunnerInputException("held release not found")
}

private fun optionalBoolean(args: JsonObject, name: String): Boolean {
    val value = args.get(name) ?: return false
    if (value.isJsonNull) return false
    require(value.isJsonPrimitive && value.asJsonPrimitive.isBoolean) { "$name must be a boolean" }
    return value.asBoolean
}

private fun optionalLong(args: JsonObject, name: String): Long? {
    val value = args.get(name) ?: return null
    if (value.isJsonNull) return null
    require(value.isJsonPrimitive && value.asJsonPrimitive.isNumber &&
        Regex("-?(0|[1-9][0-9]*)").matches(value.asString)) { "$name must be an integer" }
    return value.asString.toLong()
}

private fun number(args: JsonObject, name: String): Double {
    val value = args.get(name) ?: return Double.NaN
    if (value.isJsonNull) return Double.NaN
    require(value.isJsonPrimitive && value.asJsonPrimitive.isNumber) { "$name must be a number" }
    return value.asDouble
}

private class Filters(args: JsonObject) {
    val country = optionalString(args, "country")
    val type = optionalString(args, "type")
    val kind = optionalString(args, "kind")
    val source = optionalString(args, "source")
    val sourceType = optionalString(args, "source_type")
    val flagged = optionalBoolean(args, "include_flagged")
    val fallback = optionalBoolean(args, "include_fallback")
}

private fun stationIds(values: Iterable<Station>): JsonArray = JsonArray().apply {
    values.forEach { add(it.stationId) }
}

private fun station(value: Station?): com.google.gson.JsonElement {
    if (value == null) return com.google.gson.JsonNull.INSTANCE
    return JsonObject().apply {
        addProperty("station_id", value.stationId)
        addProperty("name", value.name)
        addProperty("country", value.country)
        addProperty("lat", value.lat)
        addProperty("lon", value.lon)
        addProperty("type", value.raw.string("type")?.let { value.type.value })
        addProperty("kind", value.kind?.value)
        addProperty("timezone", value.timezone)
        add("aliases", JsonObject().apply {
            value.aliases.forEach { (key, ids) -> add(key, JsonArray().apply { ids.forEach { add(it) } }) }
        })
        addProperty("status", value.status.value)
        addProperty("is_reference", value.isReference)
        addProperty("is_subordinate", value.isSubordinate)
        addProperty("is_tide", value.isTide)
        addProperty("is_current", value.isCurrent)
        addProperty("recommended_set_id", value.recommendedSet?.setId)
        value.recommendedIsFallback?.let { addProperty("recommended_is_fallback", it) }
    }
}

private suspend fun handle(request: JsonObject): JsonObject {
    val op = request.get("op")
    require(op != null && op.isJsonPrimitive && op.asJsonPrimitive.isString) { "op must be a string" }
    val args = request.getAsJsonObject("args") ?: JsonObject()
    val result = when (op.asString) {
        "open" -> {
            require(args.keySet().all { it in setOf("release", "file", "mode", "cache_dir", "offline", "base_url",
                "timeout", "proxy", "ca_file", "user_agent", "on_network_error", "auto_update", "update_interval",
                "verify_on_open", "commercial_only", "commercial_basis", "historical_offsets_policy") }) { "unknown open option" }
            val file = optionalString(args, "file")
            val mode = args.get("mode")?.let { value ->
                require(value.isJsonPrimitive && value.asJsonPrimitive.isString) { "mode must be a string" }
                Mode.entries.firstOrNull { it.value == value.asString } ?: Mode.OTHER
            } ?: Mode.STREAM
            val networkPolicy = optionalString(args, "on_network_error")?.let { value ->
                OnNetworkError.entries.firstOrNull { it.value == value } ?: OnNetworkError.OTHER
            }
            val timeout = args.get("timeout")?.takeUnless { it.isJsonNull }?.let { number(args, "timeout") }
            val updateInterval = args.get("update_interval")?.takeUnless { it.isJsonNull }?.let { number(args, "update_interval") } ?: 86400.0
            val offline = args.get("offline")?.takeUnless { it.isJsonNull }?.let { optionalBoolean(args, "offline") }
            val opened = OpenTideConstants.open(release = optionalString(args, "release"), file = file, mode = mode,
                offline = offline, baseUrl = optionalString(args, "base_url"), timeout = timeout,
                proxy = optionalString(args, "proxy"), caFile = optionalString(args, "ca_file"),
                userAgent = optionalString(args, "user_agent"), onNetworkError = networkPolicy,
                autoUpdate = optionalBoolean(args, "auto_update"), updateInterval = updateInterval,
                verifyOnOpen = optionalBoolean(args, "verify_on_open"),
                cacheDir = optionalString(args, "cache_dir"),
                commercialOnly = optionalBoolean(args, "commercial_only"),
                commercialBasis = optionalString(args, "commercial_basis") ?: "strict",
                historicalOffsetsPolicy = optionalString(args, "historical_offsets_policy") ?: "fallback")
            client?.close()
            client = opened
            JsonObject().apply {
                addProperty("datestamp", opened.release.datestamp)
                addProperty("loaded_from", opened.loadedFrom.value)
                addProperty("format_version", opened.release.formatVersion)
            }
        }
        "download" -> {
            val selected = optionalString(args, "release") ?: "latest"
            val destination = optionalString(args, "to") ?: throw RunnerInputException("to must be a string")
            val values = args.get("formats")
            val formats = if (values == null || values.isJsonNull) listOf(Format.JSONL) else {
                require(values.isJsonArray) { "formats must be an array" }
                values.asJsonArray.map { value ->
                    require(value.isJsonPrimitive && value.asJsonPrimitive.isString) { "format must be a string" }
                    Format.entries.firstOrNull { it.value == value.asString } ?: Format.OTHER
                }
            }
            val paths = requireNotNull(client) { "not open" }.download(selected, destination, formats, optionalBoolean(args, "overwrite"))
            JsonObject().apply { add("paths", gson.toJsonTree(paths.map { File(it).name }.sorted())) }
        }
        "prune" -> JsonObject().apply {
            add("removed", gson.toJsonTree(requireNotNull(client) { "not open" }.prune(optionalLong(args, "keep") ?: 3)))
        }
        "verify" -> JsonObject().apply {
            addProperty("verified", requireNotNull(client) { "not open" }.verify())
        }
        "releases" -> JsonObject().apply {
            add("releases", JsonArray().apply { requireNotNull(client) { "not open" }.releases().forEach { add(releaseInfo(it)) } })
        }
        "check_for_update" -> JsonObject().apply {
            val value = requireNotNull(client) { "not open" }.checkForUpdate()
            add("release", value?.let { releaseInfo(it) } ?: com.google.gson.JsonNull.INSTANCE)
        }
        "update" -> JsonObject().apply {
            val value = requireNotNull(client) { "not open" }.update()
            addProperty("updated", value.updated)
            addProperty("from", value.from)
            addProperty("to", value.to)
        }
        "latest" -> JsonObject().apply {
            add("release", releaseInfo(requireNotNull(client) { "not open" }.latest()))
        }
        "hold_release" -> {
            val name = optionalString(args, "name") ?: throw RunnerInputException("name must be a string")
            heldReleases[name] = requireNotNull(client) { "not open" }.release
            JsonObject()
        }
        "last_error" -> JsonObject().apply {
            addProperty("code", requireNotNull(client) { "not open" }.lastError?.code)
        }
        "loaded_from" -> JsonObject().apply {
            addProperty("loaded_from", requireNotNull(client) { "not open" }.loadedFrom.value)
        }
        "cached_releases" -> JsonObject().apply {
            add("datestamps", gson.toJsonTree(requireNotNull(client) { "not open" }.cachedReleases()))
        }
        "station_count" -> JsonObject().apply {
            addProperty("station_count", requireNotNull(client) { "not open" }.release.stationCount)
        }
        "release_metadata" -> {
            val release = releaseTarget(request)
            JsonObject().apply {
                addProperty("datestamp", release.datestamp)
                addProperty("created", release.created?.toString())
                addProperty("format_version", release.formatVersion)
                addProperty("concept_doi", release.conceptDoi)
                addProperty("zenodo_version_doi", release.zenodoVersionDoi)
                add("source_versions", gson.toJsonTree(release.sourceVersions))
                addProperty("build_commit", release.buildCommit)
                addProperty("changelog_url", release.changelogUrl)
            }
        }
        "stats" -> {
            val stats = requireNotNull(client) { "not open" }.release.stats
            JsonObject().apply { add("stats", JsonObject().apply {
                add("type", gson.toJsonTree(stats.type))
                add("kind", gson.toJsonTree(stats.kind))
                add("country", gson.toJsonTree(stats.country))
                add("source", gson.toJsonTree(stats.source))
                add("qc_status", gson.toJsonTree(stats.qcStatus))
            }) }
        }
        "licences" -> JsonObject().apply {
            add("licences", JsonArray().apply { requireNotNull(client) { "not open" }.release.licences.forEach { add(licence(it)) } })
        }
        "conventions" -> JsonObject().apply {
            add("conventions", JsonArray().apply { requireNotNull(client) { "not open" }.release.conventions.forEach { add(convention(it)) } })
        }
        "convention" -> JsonObject().apply {
            add("convention", convention(requireNotNull(client) { "not open" }.release.convention(optionalString(args, "convention_id") ?: "")))
        }
        "station_validation" -> {
            val station = requireNotNull(client) { "not open" }.station(optionalString(args, "station_id") ?: "")
            JsonObject().apply {
                add("validation", station?.let { row -> JsonArray().apply { row.validation.forEach { add(validation(it)) } } } ?: com.google.gson.JsonNull.INSTANCE)
            }
        }
        "constant_set" -> {
            val station = requireNotNull(client) { "not open" }.station(optionalString(args, "station_id") ?: "")
            JsonObject().apply { add("set", constantSet(station?.constantSet(optionalString(args, "set_id") ?: ""))) }
        }
        "constituents", "constituent", "provenance", "set_validation" -> {
            val station = requireNotNull(client) { "not open" }.station(optionalString(args, "station_id") ?: "")
            val set = station?.constantSet(optionalString(args, "set_id") ?: "")
            when (op.asString) {
                "constituents" -> JsonObject().apply {
                    add("constituents", set?.let { row -> JsonArray().apply { row.constituents.forEach { add(constituent(it)) } } } ?: com.google.gson.JsonNull.INSTANCE)
                }
                "constituent" -> JsonObject().apply { add("constituent", constituent(set?.constituent(optionalString(args, "name") ?: ""))) }
                "provenance" -> JsonObject().apply {
                    add("provenance", set?.let { provenance(it.provenance) } ?: com.google.gson.JsonNull.INSTANCE)
                    add("raw", json(set?.provenance?.raw))
                }
                else -> JsonObject().apply {
                    add("validation", set?.let { row -> JsonArray().apply { row.validation.forEach { add(validation(it)) } } } ?: com.google.gson.JsonNull.INSTANCE)
                }
            }
        }
        "licence" -> JsonObject().apply {
            add("licence", licence(requireNotNull(client) { "not open" }.release.licence(optionalString(args, "licence_id") ?: "")))
        }
        "attribution" -> {
            val opened = requireNotNull(client) { "not open" }
            val ids = args.get("station_ids")
            val stations = if (ids == null || ids.isJsonNull) null else ids.asJsonArray.map {
                opened.station(it.asString) ?: throw RunnerInputException("unknown station")
            }
            JsonObject().apply { addProperty("attribution", opened.attribution(stations)) }
        }
        "tombstone" -> {
            val value = requireNotNull(client) { "not open" }.tombstone(optionalString(args, "station_id") ?: "")
            JsonObject().apply { add("tombstone", if (value == null) com.google.gson.JsonNull.INSTANCE else JsonObject().apply {
                addProperty("station_id", value.stationId); addProperty("name", value.name)
                addProperty("status", value.status.value); addProperty("removed_in", value.removedIn)
                addProperty("removed_reason", value.removedReason.value); addProperty("merged_into", value.mergedInto)
                addProperty("detail", value.detail)
            }) }
        }
        "reference_station", "subordinates_of" -> {
            val opened = requireNotNull(client) { "not open" }
            val value = opened.station(optionalString(args, "station_id") ?: "")
            if (op.asString == "reference_station") JsonObject().apply {
                addProperty("station_id", value?.let { opened.referenceStation(it)?.stationId })
            } else JsonObject().apply {
                add("station_ids", value?.let { stationIds(opened.subordinatesOf(it)) } ?: com.google.gson.JsonNull.INSTANCE)
            }
        }
        "recommended_set", "constant_sets", "subordinate_offsets" -> {
            val value = requireNotNull(client) { "not open" }.station(optionalString(args, "station_id") ?: "")
            when (op.asString) {
                "recommended_set" -> JsonObject().apply { addProperty("set_id", value?.recommendedSet?.setId) }
                "constant_sets" -> JsonObject().apply {
                    add("set_ids", value?.let { row -> JsonArray().apply { row.constantSets(optionalBoolean(args, "include_no_constants")).forEach { add(it.setId) } } } ?: com.google.gson.JsonNull.INSTANCE)
                }
                else -> JsonObject().apply {
                    val offsets = value?.subordinateOffsets
                    add("offsets", if (offsets == null) com.google.gson.JsonNull.INSTANCE else JsonObject().apply {
                        addProperty("reference_station_id", offsets.referenceStationId)
                        addProperty("time_offset_high_min", offsets.timeOffsetHighMin); addProperty("time_offset_low_min", offsets.timeOffsetLowMin)
                        addProperty("height_offset_high", offsets.heightOffsetHigh); addProperty("height_offset_low", offsets.heightOffsetLow)
                        addProperty("height_adjusted_type", offsets.heightAdjustedType.value); addProperty("licence_id", offsets.licenceId)
                    })
                }
            }
        }
        "tombstone_count" -> JsonObject().apply {
            addProperty("tombstone_count", requireNotNull(client) { "not open" }.release.tombstoneCount)
        }
        "constituent_names" -> JsonObject().apply {
            add("names", JsonArray().apply { requireNotNull(client) { "not open" }.release.constituentNames.forEach { add(it) } })
        }
        "citation" -> JsonObject().apply {
            addProperty("citation", requireNotNull(client) { "not open" }.release.citation)
        }
        "station_by_alias" -> JsonObject().apply {
            val opened = requireNotNull(client) { "not open" }
            addProperty("station_id", opened.stationByAlias(optionalString(args, "system") ?: "", optionalString(args, "alias_id") ?: "")?.stationId)
        }
        "stations", "iter_stations", "bbox", "near", "nearest" -> {
            val opened = requireNotNull(client) { "not open" }
            val filters = Filters(args)
            val country = filters.country
            val type = filters.type
            val kind = filters.kind
            val source = filters.source
            val sourceType = filters.sourceType
            val flagged = filters.flagged
            val fallback = filters.fallback
            when (op.asString) {
                "stations" -> JsonObject().apply {
                    add("station_ids", stationIds(opened.stations(country, type, kind, source, sourceType, flagged, fallback)))
                }
                "iter_stations" -> JsonObject().apply {
                    add("station_ids", stationIds(opened.iterStations(country, type, kind, source, sourceType, flagged, fallback).asSequence().asIterable()))
                }
                "bbox" -> JsonObject().apply {
                    val south = number(args, "south")
                    val west = number(args, "west")
                    val north = number(args, "north")
                    val east = number(args, "east")
                    val limit = optionalLong(args, "limit")
                    val stations = if (optionalString(request, "on") == null) {
                        opened.bbox(south, west, north, east, limit, country, type, kind, source, sourceType, flagged, fallback)
                    } else {
                        releaseTarget(request).bbox(south, west, north, east, limit, country, type, kind, source, sourceType, flagged, fallback)
                    }
                    add("station_ids", stationIds(stations))
                }
                "near" -> {
                    val values = opened.near(number(args, "lat"), number(args, "lon"), number(args, "radius_km"), optionalLong(args, "limit"), country, type, kind, source, sourceType, flagged, fallback)
                    JsonObject().apply {
                        add("station_ids", stationIds(values.map { it.station }))
                        add("distance_km", JsonArray().apply { values.forEach { add(it.distanceKm) } })
                    }
                }
                else -> {
                    val maxKm = if (args.get("max_km") == null || args.get("max_km").isJsonNull) null else number(args, "max_km")
                    val value = opened.nearest(number(args, "lat"), number(args, "lon"), maxKm, country, type, kind, source, sourceType, flagged, fallback)
                    JsonObject().apply {
                        addProperty("station_id", value?.station?.stationId)
                        addProperty("distance_km", value?.distanceKm)
                    }
                }
            }
        }
        "station", "require_station" -> {
            val id = optionalString(args, "station_id") ?: ""
            val value = if (optionalString(request, "on") == null) {
                val opened = requireNotNull(client) { "not open" }
                if (op.asString == "station") opened.station(id) else opened.requireStation(id)
            } else {
                val target = releaseTarget(request)
                if (op.asString == "station") target.station(id) else target.requireStation(id)
            }
            JsonObject().apply { add("station", station(value)) }
        }
        "search" -> {
            val opened = requireNotNull(client) { "not open" }
            val limitValue = args.get("limit")
            val limit = if (limitValue == null || limitValue.isJsonNull) null else {
                require(limitValue.isJsonPrimitive && limitValue.asJsonPrimitive.isNumber &&
                    Regex("-?(0|[1-9][0-9]*)").matches(limitValue.asString)) { "limit must be an integer" }
                limitValue.asString.toLong()
            }
            val results = opened.search(optionalString(args, "name") ?: "", limit, optionalString(args, "match"),
                optionalString(args, "country"), optionalString(args, "type"), optionalString(args, "kind"),
                optionalString(args, "source"), optionalString(args, "source_type"),
                optionalBoolean(args, "include_flagged"), optionalBoolean(args, "include_fallback"))
            JsonObject().apply { add("station_ids", JsonArray().apply { results.forEach { add(it.stationId) } }) }
        }
        "release_files" -> {
            val opened = requireNotNull(client) { "not open" }
            JsonObject().apply {
                add("files", JsonArray().apply {
                    opened.release.files.forEach { file -> add(JsonObject().apply {
                        addProperty("name", file.name)
                        addProperty("url", file.url)
                        addProperty("size", file.size)
                        addProperty("sha256", file.sha256)
                    }) }
                })
            }
        }
        "close" -> {
            client?.close()
            JsonObject()
        }
        else -> throw UnsupportedOperationException("Kotlin runner operation is not implemented: ${op.asString}")
    }
    return JsonObject().apply {
        addProperty("ok", true)
        add("result", result)
    }
}

private fun failure(error: Exception): JsonObject = JsonObject().apply {
    addProperty("ok", false)
    add("error", JsonObject().apply {
        addProperty("code", when (error) {
            is OpenTideConstantsException -> error.code
            is RunnerInputException -> "invalid_argument"
            else -> "uncaught:${error.javaClass.simpleName}"
        })
        addProperty("message", error.message ?: error.javaClass.simpleName)
        if (error is OpenTideConstantsException) {
            add("fields", errorField(error.fields))
        }
    })
}

suspend fun main() {
    val output = System.out.bufferedWriter(Charsets.UTF_8)
    try {
        output.write(ToolJson.stringify(hello()))
        output.newLine()
        output.flush()
    } catch (error: Exception) {
        System.err.println("cannot load the SDK: ${error.javaClass.simpleName}: ${error.message}")
        exitProcess(3)
    }
    val input = System.`in`.bufferedReader(Charsets.UTF_8)
    while (true) {
        val line = input.readLine() ?: break
        if (line.isNotBlank()) {
            val reply = try {
                val request = try {
                    ToolJson.parse(line).also { require(it.isJsonObject) { "a request must be a JSON object" } }
                } catch (error: Exception) {
                    System.err.println("bad request line: ${error.javaClass.simpleName}: ${error.message}")
                    throw error
                }
                val objectValue = request.asJsonObject
                val op = objectValue.get("op")
                if (op != null && op.isJsonPrimitive && op.asJsonPrimitive.isString && op.asString == "raw") {
                    writeRawResponse(rawValue(objectValue.getAsJsonObject("args") ?: JsonObject()), output)
                    null
                } else {
                    handle(objectValue)
                }
            } catch (error: Exception) {
                failure(error)
            }
            if (reply != null) {
                output.write(ToolJson.stringify(reply))
                output.newLine()
                output.flush()
            }
        }
    }
    client?.close()
}
