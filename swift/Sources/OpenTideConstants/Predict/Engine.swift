import Foundation

internal struct PredictionContext {
    let station: Station
    let constants: ConstantSet
    let table: AstroTable
    var method: PredictionMethod = .harmonic
    var reference: Station?
    var referenceBin: Int64?
    var binNumber: Int64?
    var offsets: JSONValue = .null
    var selectedOffsetId: String?
    var total: HarmonicSum?
    var minor: HarmonicSum?
    var currentBin: JSONValue = .null
    var sigma: Double = 1.0
    var datumName: String?
    var datumKind: String?
    var datumUncertainty: Double?
    var datumMethod: String?
    var datumFlags: [String] = []
    var requestedProfile: String?
    var resolvedProfile: String?
    var selectionStatus: String?
    var selectionEvidence: String?
    var omitted: [CurrentEventType]?
}

internal enum Predict {
    static func window(_ start: Date, _ stop: Date, stepS: Int64? = nil) throws -> (Double, Double) {
        let start = try predictionInstant(start), stop = try predictionInstant(stop)
        guard start <= stop else { throw OpenTideConstantsError.invalidArgument("start must not be after stop") }
        if let stepS, stepS <= 0 { throw OpenTideConstantsError.invalidArgument("step_s must be a positive integer") }
        return (start, stop)
    }
    static func options(_ binNumber: Int64?) throws {
        if let binNumber, !(1...9007199254740991).contains(binNumber) {
            throw OpenTideConstantsError.invalidArgument("bin_number must be an integer from 1 to 2^53 - 1")
        }
    }
    static func optionExclusion(setId: String?, offsetId: String?) throws {
        if offsetId != nil && setId != nil { throw OpenTideConstantsError.invalidArgument("set_id and offset_id are mutually exclusive") }
    }
    static func chosen(_ release: Release, station: Station, setId: String?) throws -> ConstantSet? {
        guard let setId else { return release.predictionRecommendation(for: station) }
        guard let constants = station.constantSet(setId: setId) else {
            throw OpenTideConstantsError.invalidArgument("set_id \(setId) is not a set of \(station.stationId)")
        }
        if !release.commerciallyEligible(constants.raw) {
            throw OpenTideConstantsError.invalidArgument("commercial_only refuses set_id \(setId)")
        }
        return constants
    }
    static func table(_ release: Release, constants: ConstantSet) throws -> AstroTable {
        if !constants.raw["astronomy_correction"].isNull && constants.raw["astronomy_correction"].string != "source_daily_utc_noon" { throw OpenTideConstantsError.unsupported("unknown daily astronomy") }
        let convention = constants.convention
        guard convention.v0Model == "schureman_tcd", convention.nodalHandling == .fUAtPrediction else {
            throw OpenTideConstantsError.unsupportedConvention("unsupported convention \(convention.conventionId)")
        }
        let id = convention.raw["astro_table_id"].string ?? ""
        guard let table = try release.astroTable(id: id) else {
            throw OpenTideConstantsError.noAstroTable("release \(release.datestamp) has no astro table \"\(id)\" for convention \"\(convention.conventionId)\". Format 1.0 requires astro_tables when a convention uses f_u_at_prediction; this file was written before that revision or is invalid.")
        }
        return table
    }
    static func historicalReferenceTable(_ release: Release, constants: ConstantSet) throws -> AstroTable {
        let selected = try table(release, constants: constants)
        guard selected.raw["v0_model"].string == constants.convention.v0Model,
              constants.convention.tablesSha256 == nil || selected.raw["tables_sha256"].string == constants.convention.tablesSha256 else {
            throw OpenTideConstantsError.unsupportedConvention("unsupported convention \(constants.convention.conventionId)")
        }
        for constituent in constants.raw["constituents"].array {
            _ = try selected.row(constituent["name"].string ?? "")
        }
        return selected
    }
    static func unavailable(_ missing: String?) -> OpenTideConstantsError {
        .datumUnavailable("datum is missing \(missing ?? "None")", ["missing": missing.map(JSONValue.string) ?? .null])
    }
    static func datum(_ raw: JSONValue, requested: String?, context: inout PredictionContext, published: Bool = false) throws -> Double {
        let requested = requested ?? "mean_level"
        if requested == "mean_level" && !published {
            context.datumName = requested
            return 0.0
        }
        if !published, let named = raw["named"][requested].number, raw["basis"][requested]["_retained_mean"].bool == true {
            datumMetadata(&context, key: requested, basis: raw["basis"][requested])
            return -named
        }
        let msl: Double
        if raw["zero"].string == "harmonic_mean" && !published {
            msl = 0.0
        } else {
            guard let offset = raw["msl_offset_m"].number else { throw unavailable("msl_offset_m") }
            msl = offset
        }
        if requested == "zero" && !published {
            context.datumName = raw["zero_name"].string ?? raw["zero"].string ?? "unknown"
            return msl
        }
        let key = requested == "chart" ? raw["chart_datum"].string : requested
        if requested == "chart" && key == nil { throw unavailable("chart_datum") }
        guard let key, let named = raw["named"][key].number else { throw unavailable(key) }
        let basis = raw["basis"][key]
        if published && basis["kind"].string != "published" { throw unavailable("published chart datum") }
        datumMetadata(&context, key: key, basis: basis)
        return msl - named
    }
    static func datumMetadata(_ context: inout PredictionContext, key: String?, basis: JSONValue) {
        context.datumName = key
        context.datumKind = basis["kind"].string
        context.datumUncertainty = basis["uncertainty_m"].number
        if basis["_retained"].bool == true {
            context.datumMethod = basis["method"].string
            context.datumFlags = basis["flags"].array.compactMap(\.string)
        }
    }
    static func subordinateDatum(_ offsets: JSONValue, requested: String?, context: inout PredictionContext) throws -> Double {
        let datum = offsets["datum"], chart = datum["chart_datum"].string
        let key = requested == nil || requested == "chart" ? chart : requested
        let term: Double
        if requested == nil || requested == "chart" { term = 0.0 }
        else if let key, let named = datum["named"][key].number {
            term = (chart.flatMap { datum["named"][$0].number } ?? 0.0) - named
        } else { throw unavailable(requested) }
        let basis = key.map { datum["basis"][$0] } ?? .null
        datumMetadata(&context, key: key, basis: basis)
        return term
    }
    static func reference(_ release: Release, offsets: JSONValue, quantity: Quantity, binNumber: Int64? = nil) throws -> (Station, ConstantSet) {
        let id = offsets["reference_station_id"].string ?? ""
        guard let station = try release.station(stationId: id) else {
            throw OpenTideConstantsError.referenceUnavailable("reference \(id) has no usable set", ["reference_station_id": .string(id)])
        }
        let candidates = station.constantSets(includeNoConstants: true).filter { cs in
            cs.quantity == quantity && [.ok, .flagged].contains(cs.qcStatus) && (quantity == .waterLevel ? cs.source == "noaa" : cs.raw["current_bins"].array.contains { $0["bin"].integer == binNumber })
        }
        let selected: ConstantSet?
        if release.commercialOnly && release.commercialBasis == "strict" {
            let preferred = release.predictionRecommendation(for: station)?.setId
            let ordered = candidates.sorted {
                ($0.setId == preferred ? "" : $0.setId) < ($1.setId == preferred ? "" : $1.setId)
            }
            selected = ordered.first(where: { release.commerciallyEligible($0.raw) }) ?? ordered.first
        } else {
            selected = candidates.first
        }
        guard let constants = selected else { throw OpenTideConstantsError.referenceUnavailable("reference \(id) has no usable set", ["reference_station_id": .string(id)]) }
        if !release.commerciallyEligible(constants.raw) {
            if release.commercialBasis == "strict" && !constants.licence.commercialUse {
                throw OpenTideConstantsError.referenceUnavailable("commercial_only refuses reference licence \(constants.licence.licenceId)", ["reference_station_id": .string(id)])
            }
            throw OpenTideConstantsError.referenceUnavailable("commercial_only refuses reference set", ["reference_station_id": .string(id)])
        }
        if release.commercialOnly {
            for licenceId in [offsets["licence_id"].string, constants.licence.licenceId] {
                if let licenceId, release.licById[licenceId]?.commercialUse != true {
                    throw OpenTideConstantsError.referenceUnavailable("commercial_only refuses reference licence \(licenceId)", ["reference_station_id": .string(id)])
                }
            }
        }
        return (station, constants)
    }
    static func bin(_ station: Station, bins: [JSONValue], requested: Int64?) throws -> JSONValue {
        let chosen = requested ?? station.raw["default_current_bin"].integer ?? bins.compactMap { $0["bin"].integer }.min()
        guard let row = bins.first(where: { $0["bin"].integer == chosen }) else {
            throw OpenTideConstantsError.binNotFound("bin_number \(chosen.map(String.init) ?? "None") is not available")
        }
        return row
    }
    static func current(_ context: inout PredictionContext, row: JSONValue) throws {
        if !context.constants.raw["astronomy_correction"].isNull { throw OpenTideConstantsError.unsupported("daily current astronomy is not implemented") }
        context.currentBin = row
        let azimuth = row["azimuth_deg"].number ?? 0.0, flood = row["mean_flood_dir_deg"].number
        context.sigma = flood == nil || cos((azimuth - flood!) * predictionRAD) >= 0 ? 1.0 : -1.0
        context.total = try HarmonicSum(context.table, row["constituents"].array, amplitude: "major_amplitude_ms", phase: "major_phase_deg", mean: row["mean_major_ms"].number ?? 0.0)
        context.minor = try HarmonicSum(context.table, row["constituents"].array, amplitude: "minor_amplitude_ms", phase: "minor_phase_deg", mean: row["mean_minor_ms"].number ?? 0.0)
    }
    static func profileSelection(_ profile: String?, station: Station, setId: String?, offsetId: String?) throws -> (String?, String?, String?, String?, String?, String?) {
        try optionExclusion(setId: setId, offsetId: offsetId)
        if let profile, profile != "observed-best" && profile != "official" {
            throw OpenTideConstantsError.invalidArgument("unknown prediction profile: \(profile)")
        }
        if profile == nil && (setId != nil || offsetId != nil) { return (setId, nil, nil, nil, nil, offsetId) }
        let resolved = profile ?? "observed-best"
        let profiles = station.raw["prediction_profiles"]
        let binding = profiles[resolved]
        let selected = profiles.isNull ? station.raw["recommended_set_id"].string : binding["set_id"].string
        let selectedOffset = binding["offset_id"].string
        if !profiles.isNull && binding.isNull { throw OpenTideConstantsError.invalidRelease("missing prediction profile binding") }
        if let setId, setId != selected { throw OpenTideConstantsError.invalidArgument("profile and set_id select different sets") }
        if let offsetId, offsetId != selectedOffset { throw OpenTideConstantsError.invalidArgument("profile and offset_id select different models") }
        return (setId ?? (profiles.isNull ? nil : selected), resolved, resolved, profiles.isNull ? "unmeasured" : binding["selection_status"].string, binding["selection_evidence"].string, offsetId ?? selectedOffset)
    }
    static func datumSources(_ release: Release, station: Station, selected: ConstantSet?, setId: String?) throws -> DatumSources {
        var declarations: [DatumDeclaration] = []
        var alternatives: [DatumAlternativePath] = []
        let sets = try station.raw["constant_sets"].array.map { raw -> ConstantSet in
            guard let identity = raw["set_id"].string, let model = station.constantSet(setId: identity) else {
                throw OpenTideConstantsError.invalidRelease("raw constant set has no matching station model")
            }
            return model
        }
        func key(_ base: String, _ name: String) -> String { base + "[" + RetainedDatum.text(.string(name)) + "]" }
        func owner(_ constants: ConstantSet) -> (Int, JSONValue)? {
            let matches = station.sourceRecords.enumerated().filter { _, source in
                let aliases = ["gesla": "gesla-fit", "ticon": "ticon-4"]
                return (aliases[source.source] ?? source.source) == constants.source
                    && ["source_record_id", "source_version", "source_model"].allSatisfy {
                        source.raw.object.keys.contains($0) == constants.raw.object.keys.contains($0)
                            && source.raw[$0] == constants.raw[$0]
                    }
                    && source.publishedSetIds.contains(constants.setId)
            }
            guard matches.count == 1, let match = matches.first else { return nil }
            return (match.offset, match.element.raw)
        }
        func declaration(_ candidate: JSONValue, path: String, scope: String, boundSet: String?, metadata: JSONValue) {
            guard !candidate.isNull, setId == nil || scope == "station" || (scope == "set" && boundSet == setId) else { return }
            declarations.append(DatumDeclaration(scope: scope, setId: boundSet, source: metadata["source"].string,
                sourceRecordId: metadata["source_record_id"].string, sourceVersion: metadata["source_version"].string,
                disposition: metadata["disposition"].string, licenceId: metadata["licence_id"].string,
                upstreamLicenceId: metadata["upstream_licence_id"].string,
                publishedSetIds: metadata["published_set_ids"].array.compactMap(\.string), fieldPath: path,
                candidate: candidate, provenance: metadata["provenance"]))
        }
        func nonempty(_ value: JSONValue) -> Bool {
            switch value {
            case .null: return false
            case .array(let values): return !values.isEmpty
            case .object(let values): return !values.isEmpty
            case .string(let value): return !value.isEmpty
            default: return true
            }
        }
        func qualifications(_ route: JSONValue, path: String, sourceOwner: (Int, JSONValue)?) -> [JSONValue] {
            var result: [JSONValue] = []
            func emit(_ path: String, _ value: JSONValue) {
                let entry: JSONValue = .object(["field_path": .string(path), "value": value])
                if !result.contains(entry) { result.append(entry) }
            }
            if !route["qc_status"].isNull, route["qc_status"].string != "ok" { emit(key(path, "qc_status"), route["qc_status"]) }
            if nonempty(route["qc_flags"]) { emit(key(path, "qc_flags"), route["qc_flags"]) }
            for field in ["fallback", "vintage"] where !route[field].isNull { emit(key(path, field), route[field]) }
            let datum = route["datum"], datumPath = key(path, "datum")
            for field in ["flags", "limitations", "reliability", "fallback"] where nonempty(datum[field]) { emit(key(datumPath, field), datum[field]) }
            for name in datum["basis"].object.keys.sorted(by: RetainedDatum.scalarLess) {
                let basis = datum["basis"][name], basisPath = key(key(datumPath, "basis"), name)
                if !basis["kind"].isNull, basis["kind"].string != "published" { emit(key(basisPath, "kind"), basis["kind"]) }
                for field in ["flags", "limitations", "reliability", "fallback"] where nonempty(basis[field]) { emit(key(basisPath, field), basis[field]) }
            }
            if let (index, source) = sourceOwner, !source["disposition"].isNull, source["disposition"].string != "retained" {
                emit(key("$[\"source_records\"][\(index)]", "disposition"), source["disposition"])
            }
            for field in ["licence_id", "upstream_licence_id"] {
                guard let licenceId = route[field].string else { continue }
                for (index, licence) in release.meta["licences"].array.enumerated() where licence["licence_id"].string == licenceId {
                    if !licence["commercial_use"].isNull, licence["commercial_use"].bool != true {
                        emit("$release[\"licences\"][\(index)][\"commercial_use\"]", licence["commercial_use"])
                    }
                }
            }
            return result
        }
        for (index, source) in station.sourceRecords.enumerated() {
            let sourcePath = "$[\"source_records\"][\(index)]"
            for (candidateIndex, candidate) in source.raw["retained_datums"].array.enumerated() {
                var boundSet: String?
                if let identity = candidate["set_id"].string, !identity.isEmpty,
                   let constants = sets.first(where: { $0.setId == identity }), owner(constants)?.0 == index,
                   (!candidate.object.keys.contains("source_record_id") || candidate["source_record_id"] == source.raw["source_record_id"]),
                   (!candidate["input_binding"].object.keys.contains("set_id") || candidate["input_binding"]["set_id"].string == identity) {
                    boundSet = identity
                }
                declaration(candidate, path: key(sourcePath, "retained_datums") + "[\(candidateIndex)]",
                    scope: boundSet == nil ? "station" : "set", boundSet: boundSet, metadata: source.raw)
            }
            let metadata = source.originalMetadata, base = key(sourcePath, "original_metadata")
            func metadataDeclaration(_ value: JSONValue, _ path: String) {
                declaration(value, path: path, scope: "station", boundSet: nil, metadata: source.raw)
            }
            metadataDeclaration(metadata["DATUM INFORMATION"], key(base, "DATUM INFORMATION"))
            metadataDeclaration(metadata["source_header"]["DATUM INFORMATION"], key(key(base, "source_header"), "DATUM INFORMATION"))
            if let encoded = metadata["original_row_json"].string,
               let parsed = try? JSONValue.parse(Data(encoded.utf8)), case .object = parsed {
                metadataDeclaration(parsed["DATUM INFORMATION"], key(key(base, "original_row_json") + "::json", "DATUM INFORMATION"))
            }
            let parsedStation = metadata["source_parsed_harmonics"]["station"]
            let parsedPath = key(key(base, "source_parsed_harmonics"), "station")
            for field in ["datum_elevation_cm", "msl_above_datum_cm", "msl_elevation_cm"] {
                metadataDeclaration(parsedStation[field], key(parsedPath, field))
            }
            if let encoded = metadata["harmonic_models_json"].string,
               let parsed = try? JSONValue.parse(Data(encoded.utf8)), case .array(let models) = parsed {
                let modelPath = key(base, "harmonic_models_json") + "::json"
                for (modelIndex, model) in models.enumerated() {
                    metadataDeclaration(model["datum"], key(modelPath + "[\(modelIndex)]", "datum"))
                }
                for (modelIndex, model) in models.enumerated() {
                    let path = key(key(key(key(modelPath + "[\(modelIndex)]", "source_observations"), "declared_input"), "measurement"), "datum")
                    metadataDeclaration(model["source_observations"]["declared_input"]["measurement"]["datum"], path)
                }
            }
        }
        for (index, constants) in sets.enumerated() {
            let raw = constants.raw["datum"], sourceOwner = owner(constants)
            var metadata = constants.raw.object
            metadata["disposition"] = sourceOwner?.1["disposition"] ?? .null
            metadata["published_set_ids"] = sourceOwner?.1["published_set_ids"] ?? .array([])
            if !constants.raw.object.keys.contains("provenance") { metadata["provenance"] = sourceOwner?.1["provenance"] ?? .null }
            let path = "$[\"constant_sets\"][\(index)]"
            declaration(raw, path: key(path, "datum"), scope: "set", boundSet: constants.setId, metadata: .object(metadata))
            alternatives.append(DatumAlternativePath(kind: "set", setId: constants.setId, offsetId: nil,
                referenceStationId: nil, chartDatum: raw["chart_datum"].string, datum: raw,
                qualifications: qualifications(constants.raw, path: path, sourceOwner: sourceOwner)))
        }
        let offsets = station.raw["subordinate_offsets"]
        var offsetRoutes: [(path: String, identity: String?, raw: JSONValue)] = []
        if !offsets.isNull {
            let referenceId = offsets["reference_station_id"].string
            let identity = offsets["offset_id"].string ?? referenceId.map { station.stationId + "/subordinate-offsets/" + $0 }
            offsetRoutes.append(("$[\"subordinate_offsets\"]", identity, offsets))
        }
        for (index, wrapper) in station.raw["subordinate_offset_alternatives"].array.enumerated() {
            offsetRoutes.append(("$[\"subordinate_offset_alternatives\"][\(index)][\"offsets\"]", wrapper["offset_id"].string, wrapper["offsets"]))
        }
        for route in offsetRoutes {
            declaration(route.raw["datum"], path: key(route.path, "datum"), scope: "offset", boundSet: nil, metadata: route.raw)
            alternatives.append(DatumAlternativePath(kind: "offset", setId: nil, offsetId: route.identity,
                referenceStationId: route.raw["reference_station_id"].string, chartDatum: route.raw["datum"]["chart_datum"].string,
                datum: route.raw["datum"], qualifications: qualifications(route.raw, path: route.path, sourceOwner: nil)))
        }
        let raw = selected?.raw["datum"] ?? offsets["datum"]
        let chart = raw["chart_datum"].string.flatMap { $0.isEmpty ? nil : $0 }
        var limitations: [String] = []
        func limit(_ value: String?) {
            if let value, !value.isEmpty, !limitations.contains(value) { limitations.append(value) }
        }
        func limits(_ value: JSONValue) {
            for field in ["flags", "limitations"] { value[field].array.compactMap(\.string).forEach { limit($0) } }
            value["reliability"]["limitations"].array.compactMap(\.string).forEach { limit($0) }
            limit(value["fallback"]["reason"].string)
        }
        limits(raw)
        if let chart {
            let basis = raw["basis"][chart]
            if basis["kind"].string != "published" { limit(basis["kind"].string) }
            limits(basis)
        }
        let bound: Bool
        if selected != nil {
            bound = chart != nil && chart.flatMap { raw["named"][$0].number }?.isFinite == true
                && (raw["msl_offset_m"].number?.isFinite == true || raw["zero"].string == "harmonic_mean")
        } else { bound = chart != nil && !offsets.isNull && raw["zero"].string == "chart_datum" }
        if !bound, selected?.source == "fes2022", selected?.sourceType == .model { limit("model_zero_not_bound_to_chart_datum") }
        let binding = DatumPredictionBinding(chartDatum: bound ? chart : nil,
            status: bound ? (limitations.isEmpty ? "bound" : "qualified") : "unbound", limitations: limitations)
        return DatumSources(stationId: station.stationId, selectedSetId: selected?.setId, predictionBinding: binding,
            declarations: declarations, alternativePaths: alternatives)
    }
    static func context(_ release: Release, supplied: Station, quantity: Quantity, setId: String?, datum: String? = nil, binNumber: Int64? = nil, series: Bool = false, offsetId: String? = nil, profile: String? = nil, eventDefaults: Bool = false) throws -> PredictionContext {
        try release.checkOpen()
        try release.own(supplied)
        let station = try release.requireStation(stationId: supplied.stationId)
        var selection = try profileSelection(profile, station: station, setId: setId, offsetId: offsetId)
        if release.commercialOnly, release.commercialBasis == "strict",
           profile == nil, setId == nil, offsetId == nil, let boundId = selection.0,
           let bound = station.constantSet(setId: boundId), !release.commerciallyEligible(bound.raw) {
            // Keep the request when the implicit binding cannot supply an eligible model.
            selection = (nil, selection.1, nil, "unmeasured", nil, nil)
        }
        let setId = selection.0
        var offsetId = selection.5
        try options(binNumber)
        try optionExclusion(setId: setId, offsetId: offsetId)
        var selected = try chosen(release, station: station, setId: selection.0)
        var monthly: RetainedDatum.MonthlyProfile?
        if let offsetId, offsetId.hasPrefix(station.stationId + "/observed-monthly/") {
            guard let profile = RetainedDatum.monthlyProfiles(station).first(where: { $0.offsetId == offsetId }) else {
                throw OpenTideConstantsError.invalidArgument("offset_id \(offsetId) is not an authenticated monthly profile of \(station.stationId)")
            }
            guard quantity == .waterLevel else { throw OpenTideConstantsError.quantityMismatch("monthly observed offsets need water_level") }
            selected = try chosen(release, station: station, setId: profile.model.setId)
            if release.commercialOnly && release.licById[profile.source["licence_id"].string ?? ""]?.commercialUse != true {
                throw OpenTideConstantsError.invalidArgument("commercial_only refuses offset_id \(offsetId)")
            }
            monthly = profile
        }
        var usable = selected.map { [.ok, .flagged].contains($0.qcStatus) } ?? false
        var tideOffsets = station.raw["subordinate_offsets"]
        let currentOffsets = station.raw["current_offsets"].array
        // Only an inferred high/low request may prefer the current NOAA route.
        // Keep the effective recommendation and every continuous call unchanged.
        if eventDefaults, quantity == .waterLevel, setId == nil, offsetId == nil, profile == nil,
           station.raw["prediction_profiles"].isNull, station.isSubordinate,
           let selected, selected.source == "fes2022", selected.sourceType == .model,
           selected.quantity == .waterLevel, selected.qcStatus == .flagged,
           !selected.raw["fallback"].isNull, !tideOffsets.isNull,
           tideOffsets["offset_id"].isNull, tideOffsets["vintage"].isNull,
           tideOffsets["fallback"]["reason"].string != "historical_offsets" {
            offsetId = station.subordinateOffsets?.offsetId
            usable = false
        }
        if let offsetId, monthly == nil {
            guard let selectedOffsets = station.nativeOffsetModels[offsetId] else {
                throw OpenTideConstantsError.invalidArgument("offset_id \(offsetId) is not a profile of \(station.stationId)")
            }
            tideOffsets = selectedOffsets
            usable = false
        }
        let historical = tideOffsets["offset_id"].string != nil
        let blockedBetter = historical && offsetId == nil && release.betterHistoricalPath(release.byId[station.stationId]!)
        let harmonicBins = usable && selected?.quantity == .current ? selected!.raw["current_bins"].array : []
        let effectiveBin = binNumber ?? station.raw["default_current_bin"].integer
            ?? (harmonicBins.isEmpty ? currentOffsets : harmonicBins).compactMap { $0["bin"].integer }.min()
        let ownHarmonicBin = harmonicBins.contains { $0["bin"].integer == effectiveBin }
        let mixedCurrentPath = quantity == .current && setId == nil && !ownHarmonicBin
            && currentOffsets.contains { $0["bin"].integer == effectiveBin }
        if quantity == .current && setId == nil && offsetId == nil && harmonicBins.isEmpty && currentOffsets.isEmpty,
           let source = station.sourceRecords.first(where: { source in
               let metadata = source.originalMetadata
               return ["chs-current-metadata", "chs-tide-current-tables"].contains(source.source)
                   && metadata["quantity"].string == "current" && metadata["published_harmonics"].bool == false
                   && metadata["runtime_provider"].string == "CHS IWLS"
                   && ["available", "identity_unresolved"].contains(metadata["runtime_status"].string ?? "")
           }) {
            let metadata = source.originalMetadata
            var fields = ["No bundled current constants", "runtime_provider=CHS IWLS"]
            for key in ["runtime_station_id", "runtime_provider_station_id", "historical_current_station_id", "runtime_status"] {
                if let value = metadata[key].string { fields.append("\(key)=\(value)") }
            }
            let note = metadata["runtime_licence_note"].string ?? ""
            throw OpenTideConstantsError.noConstants(fields.joined(separator: "; ") + ". " + note)
        }
        if (setId == nil && !usable && station.type == .subordinate && ((!tideOffsets.isNull && !blockedBetter) || !currentOffsets.isEmpty)) || mixedCurrentPath {
            if !tideOffsets.isNull {
                guard quantity == .waterLevel else { throw OpenTideConstantsError.quantityMismatch("tide offsets need water_level") }
                let kind = tideOffsets["height_adjusted_type"].string
                guard kind == "R" || kind == "A" else { throw OpenTideConstantsError.invalidArgument("height_adjusted_type \(kind ?? "None") is not R or A") }
                if historical && release.historicalOffsetsPolicy == "exclude" {
                    throw OpenTideConstantsError.historicalOffsetsExcluded("historical_offsets_policy=exclude refuses historical prediction")
                }
                let (reference, constants) = try reference(release, offsets: tideOffsets, quantity: quantity)
                if historical { try requireHistoricalOffset(tideOffsets, release: release, reference: constants, betterPath: blockedBetter, explicit: offsetId != nil) }
                let table = try historical
                    ? historicalReferenceTable(release, constants: constants)
                    : table(release, constants: constants)
                var context = PredictionContext(station: station, constants: constants, table: table, reference: reference, offsets: tideOffsets, selectedOffsetId: offsetId)
                if offsetId != nil {
                    context.requestedProfile = selection.1
                    context.resolvedProfile = selection.2
                    context.selectionStatus = selection.3
                    context.selectionEvidence = selection.4
                }
                if !historical { _ = try HarmonicSum(table, constants.raw["constituents"].array, daily: constants.raw["astronomy_correction"].string == "source_daily_utc_noon") }
                var referenceContext = PredictionContext(station: reference, constants: constants, table: table)
                let referenceTerm = try self.datum(constants.raw["datum"], requested: "chart", context: &referenceContext, published: true)
                var effectiveOffsets = tideOffsets.object
                effectiveOffsets["datum"] = try RetainedDatum.effective(release, station: station, offsets: tideOffsets)
                let subordinateTerm = try subordinateDatum(.object(effectiveOffsets), requested: datum, context: &context)
                if offsetId != nil && !historical {
                    let basis = context.datumName.map { tideOffsets["datum"]["basis"][$0] } ?? .null
                    if let finding = basis["fallback"]["otc_finding"].string, !finding.isEmpty {
                        context.datumMethod = basis["method"].string
                        context.datumFlags.append(finding)
                    }
                }
                let highTime = tideOffsets["time_offset_high_min"].number ?? 0.0, lowTime = tideOffsets["time_offset_low_min"].number ?? 0.0
                let identity = kind == "R" ? 1.0 : 0.0
                let highHeight = tideOffsets["height_offset_high"].number ?? identity, lowHeight = tideOffsets["height_offset_low"].number ?? identity
                if kind == "R" && (highHeight <= 0 || lowHeight <= 0) { throw OpenTideConstantsError.invalidArgument("height_offset ratio must be positive") }
                if highTime == lowTime && highHeight == lowHeight {
                    context.method = .foldedOffsets
                    let multiplier = kind == "R" ? highHeight : 1.0, add = kind == "A" ? highHeight : 0.0
                    context.total = try HarmonicSum(table, constants.raw["constituents"].array, mean: multiplier * referenceTerm + add + subordinateTerm, multiplier: multiplier, shiftHours: highTime / 60.0, daily: constants.raw["astronomy_correction"].string == "source_daily_utc_noon")
                } else {
                    context.method = .offsets
                    context.total = try HarmonicSum(table, constants.raw["constituents"].array, mean: referenceTerm, daily: constants.raw["astronomy_correction"].string == "source_daily_utc_noon")
                    var offsets = tideOffsets.object
                    offsets["_subterm"] = .number(subordinateTerm)
                    context.offsets = .object(offsets)
                    if series { throw OpenTideConstantsError.extremesOnly("high and low water offsets differ, so the station has no exact curve") }
                }
                return context
            }
            guard quantity == .current else { throw OpenTideConstantsError.quantityMismatch("current offsets need current") }
            let entry = try bin(station, bins: currentOffsets, requested: binNumber)
            let (reference, constants) = try reference(release, offsets: entry, quantity: quantity, binNumber: entry["reference_bin"].integer)
            let table = try table(release, constants: constants)
            var context = PredictionContext(station: station, constants: constants, table: table, method: .offsets, reference: reference, referenceBin: entry["reference_bin"].integer, binNumber: entry["bin"].integer, offsets: entry)
            let row = try bin(reference, bins: constants.raw["current_bins"].array, requested: context.referenceBin)
            try current(&context, row: row)
            if series { throw OpenTideConstantsError.extremesOnly("subordinate currents provide events only") }
            return context
        }
        guard usable, let constants = selected else {
            throw OpenTideConstantsError.noConstants("no usable constants: \(selected?.qcStatus.rawValue ?? "None")" + (release.commercialOnly ? " (commercial_only)" : ""))
        }
        guard constants.quantity == quantity else { throw OpenTideConstantsError.quantityMismatch("\(quantity.rawValue) requires that quantity of constants") }
        let table = try table(release, constants: constants)
        var context = PredictionContext(station: station, constants: constants, table: table)
        context.requestedProfile = selection.1
        context.resolvedProfile = selection.2
        context.selectionStatus = selection.3
        context.selectionEvidence = selection.4
        if quantity == .waterLevel {
            context.total = try HarmonicSum(table, constants.raw["constituents"].array, daily: constants.raw["astronomy_correction"].string == "source_daily_utc_noon")
            let effective = try monthly.map { RetainedDatum.monthlyDatum($0, context: &context) }
                ?? RetainedDatum.effective(release, station: station, constants: constants)
            context.total!.mean = try self.datum(effective, requested: datum, context: &context)
        } else {
            if !constants.raw["astronomy_correction"].isNull { throw OpenTideConstantsError.unsupported("daily current astronomy is not implemented") }
            let row = try bin(station, bins: constants.raw["current_bins"].array, requested: binNumber)
            context.binNumber = row["bin"].integer
            try current(&context, row: row)
        }
        return context
    }
}

internal extension Predict {
    static func extremes(_ release: Release, context: PredictionContext, start: Double, stop: Double, datum: String?) throws -> ExtremeList {
        var candidates: [HarmonicEvent]
        if context.method == .offsets && start != stop {
            let offsets = context.offsets
            let margin = max(120.0, max(abs(offsets["time_offset_high_min"].number ?? 0.0), abs(offsets["time_offset_low_min"].number ?? 0.0)) + 60.0) * 60.0
            candidates = try harmonicEvents(context.total!, start: start - margin, stop: stop + margin)
            candidates = candidates.map { candidate in
                let time = candidate.time + (offsets["time_offset_" + candidate.kind + "_min"].number ?? 0.0) * 60.0
                let height = offsets["height_offset_" + candidate.kind].number
                let value = offsets["height_adjusted_type"].string == "R" ? candidate.value * (height ?? 1.0) : candidate.value + (height ?? 0.0)
                return HarmonicEvent(time: time, kind: candidate.kind, value: value + offsets["_subterm"].number!)
            }.enumerated().sorted { a, b in
                let first = floor(a.element.time + 0.5), second = floor(b.element.time + 0.5)
                return first == second ? a.offset < b.offset : first < second
            }.map(\.element)
        } else { candidates = try harmonicEvents(context.total!, start: start, stop: stop) }
        let items = candidates.filter { start <= floor($0.time + 0.5) && floor($0.time + 0.5) < stop }.map {
            Extreme(time: Date(timeIntervalSince1970: floor($0.time + 0.5)), type: ExtremeType(rawValue: $0.kind)!, heightM: $0.value)
        }
        return extremeList(release, context: context, items: items, datum: datum)
    }
    struct CurrentCandidate {
        let time: Double
        let kind: String
        let value: Double
        let direction: Double?
    }
    static func currentCandidates(_ context: PredictionContext, start: Double, stop: Double) throws -> [CurrentCandidate] {
        try currentCandidates(context, start: start, stop: stop, events: harmonicEvents)
    }
    static func unroundedCurrentCandidates(_ context: PredictionContext, start: Double, stop: Double) throws -> [CurrentCandidate] {
        try currentCandidates(context, start: start, stop: stop, events: unroundedHarmonicEvents)
    }
    private static func currentCandidates(_ context: PredictionContext, start: Double, stop: Double, events: (HarmonicSum, Double, Double, Bool) throws -> [HarmonicEvent]) throws -> [CurrentCandidate] {
        let row = context.currentBin
        let total = try HarmonicSum(context.table, row["constituents"].array, amplitude: "major_amplitude_ms", phase: "major_phase_deg", mean: context.sigma * (row["mean_major_ms"].number ?? 0.0), multiplier: context.sigma)
        var candidates: [CurrentCandidate] = []
        for event in try events(total, start, stop, false) {
            if event.kind == "high" && event.value > 0 {
                candidates.append(CurrentCandidate(time: event.time, kind: "max_flood", value: event.value, direction: row["mean_flood_dir_deg"].number))
            } else if event.kind == "low" && event.value < 0 {
                candidates.append(CurrentCandidate(time: event.time, kind: "max_ebb", value: event.value, direction: row["mean_ebb_dir_deg"].number))
            }
        }
        for event in try events(total, start, stop, true) {
            candidates.append(CurrentCandidate(time: event.time, kind: event.kind, value: 0.0, direction: nil))
        }
        return candidates.enumerated().sorted { a, b in
            a.element.time == b.element.time ? a.offset < b.offset : a.element.time < b.element.time
        }.map(\.element)
    }
    static func currents(_ release: Release, context: PredictionContext, start: Double, stop: Double, stepS: Int64) throws -> CurrentSeries {
        let theta = (context.currentBin["azimuth_deg"].number ?? 0.0) * predictionRAD
        var items: [CurrentPoint] = []
        var time = start
        while time < stop {
            let major = try context.total!.value(time), minor = try context.minor!.value(time)
            let east = major * sin(theta) + minor * sin(theta + Double.pi / 2.0)
            let north = major * cos(theta) + minor * cos(theta + Double.pi / 2.0)
            let speed = hypot(east, north)
            let direction = speed < 1e-9 ? nil : reducedAngle(atan2(east, north) / predictionRAD)
            items.append(CurrentPoint(time: Date(timeIntervalSince1970: time), velocityMajorMs: context.sigma * major, velocityMinorMs: context.sigma * minor, speedMs: speed, directionDeg: direction))
            time += Double(stepS)
        }
        return currentSeries(release, context: context, items: items)
    }
    static func currentEvents(_ release: Release, context original: PredictionContext, start: Double, stop: Double) throws -> CurrentEventList {
        var context = original
        let candidates: [CurrentCandidate]
        if context.method == .offsets {
            let entry = context.offsets
            let kinds = ["max_flood", "max_ebb", "slack_before_flood", "slack_before_ebb"]
            let kept = kinds.filter { kind in
                entry["time_adj_" + kind + "_min"].number != nil && (kind.hasPrefix("slack") || entry[kind == "max_flood" ? "flood_amp_ratio" : "ebb_amp_ratio"].number != nil)
            }
            context.omitted = kinds.filter { !kept.contains($0) }.map { CurrentEventType(rawValue: $0)! }
            let margin = max(120.0, (kept.map { abs(entry["time_adj_" + $0 + "_min"].number!) }.max() ?? 0.0) + 60.0) * 60.0
            let original = start == stop ? [] : try currentCandidates(context, start: start - margin, stop: stop + margin)
            var shifted: [CurrentCandidate] = []
            for candidate in original where kept.contains(candidate.kind) {
                let time = candidate.time + entry["time_adj_" + candidate.kind + "_min"].number! * 60.0
                var value = candidate.value, direction = candidate.direction
                if candidate.kind == "max_flood" || candidate.kind == "max_ebb" {
                    value *= entry[candidate.kind == "max_flood" ? "flood_amp_ratio" : "ebb_amp_ratio"].number!
                    direction = entry[candidate.kind == "max_flood" ? "mean_flood_dir_deg" : "mean_ebb_dir_deg"].number
                }
                shifted.append(CurrentCandidate(time: time, kind: candidate.kind, value: value, direction: direction))
            }
            candidates = shifted.enumerated().sorted { a, b in
                let first = floor(a.element.time + 0.5), second = floor(b.element.time + 0.5)
                return first == second ? a.offset < b.offset : first < second
            }.map(\.element)
        } else { candidates = try currentCandidates(context, start: start, stop: stop) }
        let items = candidates.filter { start <= floor($0.time + 0.5) && floor($0.time + 0.5) < stop }.map {
            CurrentEvent(time: Date(timeIntervalSince1970: floor($0.time + 0.5)), type: CurrentEventType(rawValue: $0.kind)!, velocityMs: $0.value, directionDeg: $0.direction)
        }
        return currentEventList(release, context: context, items: items)
    }
    static func datumInfo(setId: String?, raw: JSONValue) -> DatumInfo {
        let named = raw["named"].object, basis = raw["basis"]
        let chart = raw["chart_datum"].string.flatMap { named[$0]?.number }
        let levels = named.keys.sorted().map { key in
            let b = basis[key], control = b["control"], value = named[key]!.number!
            return DatumLevel(key: key, valueM: value, aboveChartM: chart.map { value - $0 }, kind: b["kind"].string, method: b["method"].string, sourceName: b["source_name"].string, epoch: b["epoch"].string.flatMap { $0.isEmpty ? nil : JSONValue.object(["name": .string($0)]) } ?? b["epoch"], dataSpan: b["data_span"], controlStationId: control["station_id"].string, controlSetId: control["set_id"].string, controlSourceId: control["source_id"].string, uncertaintyM: b["uncertainty_m"].number, uncertaintyBasis: b["uncertainty_basis"].string, flags: b["flags"].array.compactMap(\.string), fallback: b["fallback"].isNull ? nil : b["fallback"])
        }
        return DatumInfo(setId: setId, zero: raw["zero"].string, zeroName: raw["zero_name"].string, chartDatum: raw["chart_datum"].string, mslOffsetM: raw["msl_offset_m"].number, levels: levels)
    }
    static func ranges(_ info: DatumInfo?) -> Ranges {
        let levels = Dictionary(uniqueKeysWithValues: (info?.levels ?? []).compactMap { level in level.key.map { ($0, level) } })
        func difference(_ first: String, _ second: String) -> Double? {
            guard let high = levels[first], let low = levels[second], high.kind != nil, high.kind == low.kind, high.epoch == low.epoch else { return nil }
            return high.valueM - low.valueM
        }
        return Ranges(mn: difference("mhw", "mlw"), gt: difference("mhhw", "mllw"), dhq: difference("mhhw", "mhw"), dlq: difference("mlw", "mllw"))
    }
}

internal extension Predict {
    static func preserved(_ context: PredictionContext) -> Bool {
        context.selectedOffsetId != nil && !context.offsets.isNull && context.offsets["offset_id"].isNull
    }
    static func sourceNote(_ context: PredictionContext) -> String? {
        var notes: [String] = []
        if let method = context.datumMethod, !method.isEmpty {
            notes.append((["Retained datum method: " + method] + context.datumFlags).joined(separator: "; "))
        }
        if preserved(context) { notes.append("OTC subordinate-offset calculation; explicitly selected preserved profile; no transfer to own harmonic model.") }
        return notes.isEmpty ? nil : notes.joined(separator: "; ")
    }
    static func heightSeries(_ release: Release, context: PredictionContext, items: [HeightPoint], datum: String?) -> HeightSeries {
        let offsets = context.offsets
        let historical = offsets["offset_id"].string != nil
        var result = HeightSeries(items: items, stationId: context.station.stationId, timezone: context.station.timezone, method: context.method, setId: historical || preserved(context) ? nil : context.constants.setId, conventionId: context.constants.convention.conventionId, astroTableId: context.table.raw["astro_table_id"].string, referenceStationId: context.reference?.stationId, referenceBin: context.referenceBin, datum: datum, datumName: context.datumName, datumKind: context.datumKind, datumUncertaintyM: context.datumUncertainty, release: release.datestamp, algorithm: "otc-predict-1", offsetId: offsets["offset_id"].string ?? context.selectedOffsetId, offsetSource: preserved(context) ? nil : offsets["source"].string, offsetSourceVersion: preserved(context) ? nil : offsets["source_version"].string, historicalOffsets: historical, currentValidity: offsets["vintage"]["current_validity"].string, currentAccuracy: offsets["vintage"]["current_accuracy"].string, referenceSetId: historical || preserved(context) ? context.constants.setId : nil, referenceSourceVersion: historical || preserved(context) ? context.constants.sourceVersion : nil, reference2020Equivalence: offsets["vintage"]["reference_2020_equivalence"].string, sourceNote: historical ? "OTC historical-offset calculation using NOAA2020 parameters; retired NOAA profile; current validity unestablished; current accuracy unverified." : sourceNote(context)).withProfile(context: context)
        if preserved(context) { result.source = offsets["source"].string?.isEmpty == false ? offsets["source"].string : context.constants.source }
        return result
    }
    static func extremeList(_ release: Release, context: PredictionContext, items: [Extreme], datum: String?) -> ExtremeList {
        let offsets = context.offsets
        let historical = offsets["offset_id"].string != nil
        var result = ExtremeList(items: items, stationId: context.station.stationId, timezone: context.station.timezone, method: context.method, setId: historical || preserved(context) ? nil : context.constants.setId, conventionId: context.constants.convention.conventionId, astroTableId: context.table.raw["astro_table_id"].string, referenceStationId: context.reference?.stationId, referenceBin: context.referenceBin, datum: datum, datumName: context.datumName, datumKind: context.datumKind, datumUncertaintyM: context.datumUncertainty, release: release.datestamp, algorithm: "otc-predict-1", offsetId: offsets["offset_id"].string ?? context.selectedOffsetId, offsetSource: preserved(context) ? nil : offsets["source"].string, offsetSourceVersion: preserved(context) ? nil : offsets["source_version"].string, historicalOffsets: historical, currentValidity: offsets["vintage"]["current_validity"].string, currentAccuracy: offsets["vintage"]["current_accuracy"].string, referenceSetId: historical || preserved(context) ? context.constants.setId : nil, referenceSourceVersion: historical || preserved(context) ? context.constants.sourceVersion : nil, reference2020Equivalence: offsets["vintage"]["reference_2020_equivalence"].string, sourceNote: historical ? "OTC historical-offset calculation using NOAA2020 parameters; retired NOAA profile; current validity unestablished; current accuracy unverified." : sourceNote(context)).withProfile(context: context)
        if preserved(context) { result.source = offsets["source"].string?.isEmpty == false ? offsets["source"].string : context.constants.source }
        return result
    }
    static func currentSeries(_ release: Release, context: PredictionContext, items: [CurrentPoint]) -> CurrentSeries {
        return CurrentSeries(items: items, stationId: context.station.stationId, timezone: context.station.timezone, method: context.method, setId: context.constants.setId, conventionId: context.constants.convention.conventionId, astroTableId: context.table.raw["astro_table_id"].string, referenceStationId: context.reference?.stationId, referenceBin: context.referenceBin, datum: nil, datumName: context.datumName, datumKind: context.datumKind, datumUncertaintyM: context.datumUncertainty, release: release.datestamp, algorithm: "otc-predict-1", binNumber: context.binNumber).withProfile(context: context)
    }
    static func currentEventList(_ release: Release, context: PredictionContext, items: [CurrentEvent]) -> CurrentEventList {
        return CurrentEventList(items: items, stationId: context.station.stationId, timezone: context.station.timezone, method: context.method, setId: context.constants.setId, conventionId: context.constants.convention.conventionId, astroTableId: context.table.raw["astro_table_id"].string, referenceStationId: context.reference?.stationId, referenceBin: context.referenceBin, datum: nil, datumName: context.datumName, datumKind: context.datumKind, datumUncertaintyM: context.datumUncertainty, release: release.datestamp, algorithm: "otc-predict-1", binNumber: context.binNumber, omittedEventTypes: context.omitted).withProfile(context: context)
    }
}
