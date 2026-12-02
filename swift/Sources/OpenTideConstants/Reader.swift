import Foundation
import CZlib

internal enum Reader {
    static let _station_types: [String:String] = ["name": "T", "country": "T", "timezone": "T", "type": "T", "recommended_set_id": "T", "status": "T",
                  "constant_sets": "L", "validation": "L", "subordinate_offsets": "O", "current_offsets": "A",
                  "recommended_is_fallback": "B", "source_records": "L", "subordinate_offset_alternatives": "L", "prediction_profiles": "O"]
    static let _offset_types: [String:String] = ["reference_station_id": "T", "licence_id": "T", "height_adjusted_type": "T",
                 "time_offset_high_min": "N", "time_offset_low_min": "N", "height_offset_high": "N", "height_offset_low": "N",
                 "offset_id": "T", "source": "T", "source_type": "T", "source_version": "T", "source_record_id": "T",
                 "qc_status": "T", "qc_flags": "L", "fallback": "O", "vintage": "O", "provenance": "O"]
    static let _validation_types: [String:String] = ["set_id": "T", "reference_source": "T", "reference_station": "T", "window": "T",
                     "reference_distance_km": "N", "time_mae_min": "N", "time_p95_min": "N", "time_bias_min": "N",
                     "height_mae_m": "N", "range_error_m": "N", "missed_events": "I", "extra_events": "I",
                     "previous_release": "O"]
    static let _set_types: [String:String] = ["set_id": "T", "source": "T", "source_type": "T", "quantity": "T", "source_record_id": "T",
              "source_version": "T", "convention_id": "T", "licence_id": "T", "qc_status": "T", "constituents": "L",
              "dropped_constituents": "L", "qc_flags": "L", "record_span": "O", "datum": "O", "time_base": "O",
              "provenance": "O", "current_bins": "A", "fallback": "O"]
    static let _fallback_types: [String:String] = ["reason": "T", "basis": "T", "otc_finding": "T", "preferred_set_id": "T"]
    static let _span_types: [String:String] = ["good_samples": "I"]
    static let _datum_types: [String:String] = ["msl_offset_m": "N", "named": "O"]
    static let _constituent_types: [String:String] = ["name": "T", "source_name": "T", "doodson": "T", "kept_reason": "T", "speed_deg_per_hour": "N",
                      "amplitude_m": "N", "phase_deg": "N", "amp_uncertainty_m": "N", "phase_uncertainty_deg": "N"]
    static let _qc_flag_types: [String:String] = ["flag": "T", "reason": "T", "values": "O"]
    static let _dropped_types: [String:String] = ["name": "T", "dropped_reason": "T", "detail": "T"]
    static let _time_base_types: [String:String] = ["code": "T", "reason": "T", "declared": "T", "published": "T", "decided_in": "T",
                    "decided_build_commit": "T", "correction": "O", "months_dropped": "S", "evidence": "L"]
    static let _correction_types: [String:String] = ["from": "T", "to": "T"]
    static let _evidence_types: [String:String] = ["comparator_kind": "T", "comparator_id": "T", "detail": "T", "distance_km": "N", "lag_min": "N"]
    static let _provenance_types: [String:String] = ["adapter_version": "T", "carried_from_release": "T", "selection_reason": "T",
                     "input_sha256": "S", "decision": "O"]
    static let _source_record_types: [String:String] = ["source": "T", "source_version": "T", "source_record_id": "T", "role": "T",
                        "disposition": "T", "detail": "T", "licence_id": "T", "upstream_licence_id": "T",
                        "published_set_ids": "S", "provenance": "O", "original_metadata": "O", "original_harmonics": "O"]
    static let _source_provenance_types: [String:String] = ["input_sha256": "S", "inventory_sha256": "T"]
    static let _original_harmonic_types: [String:String] = ["format": "T", "columns": "S", "rows": "A", "annotations": "L",
                           "amplitude_unit": "T", "amplitude_unit_basis": "T", "phase_unit": "T",
                           "phase_convention": "T", "amplitude_uncertainty_unit": "T",
                           "amplitude_uncertainty_unit_basis": "T"]
}
internal extension Reader {
    struct ValidatedReleaseDocument {
        let document:JSONValue
        let links:Release.ValidatedLinks
        fileprivate init(document:JSONValue,links:Release.ValidatedLinks) { self.document=document;self.links=links }
    }
    static func decodeDocument(_ bytes:Data,readerVersion:CanonicalReaderVersion,kind:CanonicalDocumentKind)throws->CanonicalParsedDocument {
        let doc=try JSONValue.parse(bytes)
        switch kind {
        case .release:
            guard case .array=doc["stations"] else { throw OpenTideConstantsError.invalidRelease("stations missing") }
            try validateHeader(doc,readerVersion:readerVersion)
            return .release(doc)
        case .stationRow: try check(doc,_station_types,"station");return .stationRow(doc)
        case .cache: return .cache(doc)
        case .pointer,.catalogue: throw CanonicalUnimplemented.behavior("decode_release_document.metadata_source")
        }
    }
    static func validateDocumentLinks(_ doc:JSONValue)throws->ValidatedReleaseDocument {
        let (meta,entries,documents)=try releaseRows(doc)
        let (conventions,licences)=try documentLookupTables(meta)
        for row in documents.values { try validateSourceStation(row,conventions:conventions,licences:licences) }
        return ValidatedReleaseDocument(document:doc,links:try Release.validateLinks(meta:meta,entries:entries,commercialBasis:"strict",historicalOffsetsPolicy:"fallback"))
    }
    static func releaseRows(_ doc:JSONValue)throws->(JSONValue,[IndexEntry],[String:JSONValue]) {
        guard case .array=doc["stations"] else { throw OpenTideConstantsError.invalidRelease("stations missing") }
        var entries:[IndexEntry]=[],documents:[String:JSONValue]=[:]
        for row in doc["stations"].array {
            guard let id=row["station_id"].string else { throw OpenTideConstantsError.invalidRelease("station_id missing") }
            entries.append(IndexEntry.make(row));documents[id]=row
        }
        var fields=doc.object;fields.removeValue(forKey:"stations");let meta=JSONValue.object(fields)
        return (meta,entries,documents)
    }
    static func check(_ raw: JSONValue, _ fields: [String:String], _ what: String) throws {
        guard case .object = raw else { throw OpenTideConstantsError.invalidRelease("\(what): not object") }
        for (k,t) in fields {
            let v = raw[k]; if v.isNull { continue }
            let valid: Bool
            switch t {
            case "T": valid = v.string != nil
            case "N": valid = v.number?.isFinite == true
            case "I": valid = v.integer != nil
            case "B": valid = v.bool != nil
            case "O": if case .object = v { valid = true } else { valid = false }
            case "L": if case .array(let rows) = v { valid = rows.allSatisfy { if case .object = $0 { return true }; return false } } else { valid = false }
            case "S": if case .array(let rows) = v { valid = rows.allSatisfy { $0.string != nil } } else { valid = false }
            default: if case .array = v { valid = true } else { valid = false }
            }
            if !valid { throw OpenTideConstantsError.invalidRelease("\(what): \(k) wrong type") }
        }
    }
    static func licence(_ raw: JSONValue) throws -> Licence {
        try check(raw,["licence_id":"T","attribution":"T","provider":"T","commercial_use":"B","spdx":"T","restriction":"T","terms_url":"T"],"licence")
        guard raw["licence_id"].string != nil, raw["attribution"].string != nil, let commercial = raw["commercial_use"].bool else { throw OpenTideConstantsError.invalidRelease("licence needs id/attribution/commercial_use") }
        for k in ["restriction","terms_url"] { if raw.object.keys.contains(k) && raw[k].string == nil { throw OpenTideConstantsError.invalidRelease("licence \(k) not string") } }
        if !commercial && ["restriction","terms_url","spdx"].contains(where: { raw[$0].string == nil }) { throw OpenTideConstantsError.invalidRelease("noncommercial licence missing terms") }
        return Licence(raw)
    }
    static func station(_ d: JSONValue, conventions: [String:Convention], licences: [String:Licence], kind: Kind?, recommended: String?) throws -> Station {
        try check(d,_station_types,"station")
        let nativeModels = try nativeOffsetModels(d)
        try predictionProfiles(d, models: nativeModels)
        for offsets in nativeModels.values {
            try offsetMetadata(offsets)
            if let id = offsets["licence_id"].string, licences[id] == nil { throw OpenTideConstantsError.invalidRelease("offset licence unresolved") }
        }
        guard d["station_id"].string != nil, let lat=d["lat"].number, let lon=d["lon"].number, abs(lat)<=90,abs(lon)<=180 else { throw OpenTideConstantsError.invalidRelease("station id or coordinates invalid") }
        var sources: [SourceRecord] = []
        if d.object.keys.contains("source_records") && d["source_records"].array.isEmpty { throw OpenTideConstantsError.invalidRelease("source_records must be nonempty") }
        for src in d["source_records"].array {
            try check(src,_source_record_types,"source record")
            guard ["source","source_version","source_record_id","role","disposition"].allSatisfy({ src[$0].string?.isEmpty == false }),src.object.keys.contains("licence_id"), case .array = src["published_set_ids"],case .object = src["provenance"] else { throw OpenTideConstantsError.invalidRelease("source record required fields") }
            if src.object.keys.contains("detail"), src["detail"].string?.isEmpty != false { throw OpenTideConstantsError.invalidRelease("source record detail must be nonempty") }
            try check(src["provenance"],_source_provenance_types,"source provenance")
            guard case .array = src["provenance"]["input_sha256"],src["provenance"]["inventory_sha256"].string != nil else { throw OpenTideConstantsError.invalidRelease("source provenance missing hashes") }
            if src.object.keys.contains("original_metadata"), case .object = src["original_metadata"] {} else if src.object.keys.contains("original_metadata") { throw OpenTideConstantsError.invalidRelease("source metadata not object") }
            if !src["original_harmonics"].isNull {
                try check(src["original_harmonics"],_original_harmonic_types,"original harmonics")
                let h=src["original_harmonics"]
                if h.object.keys.contains("rows") && !h["rows"].array.allSatisfy({ if case .array(let r) = $0 { return r.allSatisfy { $0.string != nil } }; return false }) { throw OpenTideConstantsError.invalidRelease("original rows must be strings") }
                for a in h["annotations"].array { try check(a,["row":"I","reason":"T","detail":"T"],"annotation") }
            }
            let l=src["licence_id"].string, u=src["upstream_licence_id"].string
            if (l != nil && licences[l!] == nil) || (u != nil && licences[u!] == nil) { throw OpenTideConstantsError.invalidRelease("source licence unresolved") }
            sources.append(SourceRecord(raw:src,licence:l.flatMap { licences[$0] },upstreamLicence:u.flatMap { licences[$0] }))
        }
        let validation=d["validation"].array.map(Validation.init)
        for v in d["validation"].array { try check(v,_validation_types,"validation") }
        var sets:[ConstantSet]=[]
        for cs in d["constant_sets"].array {
            try check(cs,_set_types,"constant set")
            guard let id=cs["set_id"].string,let conv=conventions[cs["convention_id"].string ?? ""],let lic=licences[cs["licence_id"].string ?? ""] else { throw OpenTideConstantsError.invalidRelease("set identity/reference unresolved") }
            for (k,table) in [("record_span",_span_types),("datum",_datum_types),("time_base",_time_base_types),("provenance",_provenance_types),("fallback",_fallback_types)] where !cs[k].isNull { try check(cs[k],table,k) }
            if case .object=cs["provenance"]["build"] { try check(cs["provenance"]["build"],["build_commit":"T","run_id":"T","tool_versions":"O"],"provenance build") }
            if cs["provenance"]["build"]["tool_versions"].object.values.contains(where: { $0.string == nil }) { throw OpenTideConstantsError.invalidRelease("tool_versions value nonstring") }
            if !cs["time_base"]["correction"].isNull { try check(cs["time_base"]["correction"],_correction_types,"time_base correction") }
            for row in cs["time_base"]["evidence"].array { try check(row,_evidence_types,"time_base evidence") }
            for (k,table) in [("constituents",_constituent_types),("qc_flags",_qc_flag_types),("dropped_constituents",_dropped_types)] { for row in cs[k].array { try check(row,table,k) } }
            let names=cs["constituents"].array.compactMap { $0["name"].string }
            guard names.count == cs["constituents"].array.count,Set(names).count==names.count else { throw OpenTideConstantsError.invalidRelease("constituent names absent/duplicate") }
            if cs["datum"]["named"].object.values.contains(where: { $0.number == nil }) { throw OpenTideConstantsError.invalidRelease("datum value nonnumeric") }
            for q in cs["qc_flags"].array { try checkQcValues(q["values"]) }
            _ = try parseTime(cs["record_span"]["start"].string); _ = try parseTime(cs["record_span"]["end"].string)
            if cs["fallback"]["reason"].string == "historical_offsets" || cs["qc_flags"].array.contains(where: { $0["flag"].string == "fallback:historical_offsets" }) { throw OpenTideConstantsError.invalidRelease("historical label belongs to offsets") }
            sets.append(ConstantSet(raw:cs,convention:conv,licence:lic,isRecommended:id==recommended,validation:validation.enumerated().filter { $0.element.setId==id }.sorted { left,right in let a=left.element.window ?? "",b=right.element.window ?? "";return a==b ? left.offset < right.offset : a < b }.map(\.element)))
        }
        if let rid=d["recommended_set_id"].string, !sets.contains(where: { $0.setId==rid }) { throw OpenTideConstantsError.invalidRelease("recommended set unresolved") }
        if !d["aliases"].isNull { guard case .object = d["aliases"] else { throw OpenTideConstantsError.invalidRelease("malformed aliases") } }
        for alias in d["aliases"].object.values { if alias.string == nil && !( { if case .array(let values) = alias { return values.allSatisfy { $0.string != nil } }; return false }() ) { throw OpenTideConstantsError.invalidRelease("malformed aliases") } }
        if !d["subordinate_offsets"].isNull {
            try historical(d["subordinate_offsets"])
            if let lid=d["subordinate_offsets"]["licence_id"].string,licences[lid]==nil { throw OpenTideConstantsError.invalidRelease("offset licence unresolved") }
        }
        return Station(raw:d,kind:kind,recommendedSet:sets.first { $0.isRecommended },sourceRecords:sources,sets:sets.sorted { ($0.isRecommended ? "" : $0.setId) < ($1.isRecommended ? "" : $1.setId) })
    }
}
internal extension Reader {
    static func loadBGZF(_ directory:URL,stamp:String,rows:[String:String],files:[FileInfo],io:ClientIO,archiveURL:URL?,localArchive:URL?)throws->Release {
        let bootstrap=BGZF.bootstrap(stamp)
        for name in bootstrap {
            let path=directory.appendingPathComponent(name)
            guard let expected=rows[name] else { throw OpenTideConstantsError.checksumMismatch("\(name) not listed",["file":.string(name)]) }
            let actual=try SHA256.file(path)
            guard expected==actual else { throw OpenTideConstantsError.checksumMismatch("bootstrap checksum mismatch",["file":.string(name),"expected":.string(expected),"actual":.string(actual)]) }
            if let size=files.first(where:{ $0.name==name })?.size {
                guard (try FileManager.default.attributesOfItem(atPath:path.resolvingSymlinksInPath().path)[.size] as? NSNumber)?.int64Value==size else { throw OpenTideConstantsError.checksumMismatch("bootstrap size mismatch",["file":.string(name)]) }
            }
        }
        let meta=try JSONValue.parse(read(directory.appendingPathComponent("OTC_\(stamp).meta.json")))
        try validateHeader(meta)
        guard meta["release"]["datestamp"].string==stamp else { throw OpenTideConstantsError.invalidRelease("BGZF metadata datestamp differs") }
        let (binding,admitted)=try autoreleasepool { ()throws->(BGZF.Binding,[IndexEntry]) in
            let indexBytes=try gunzip(read(directory.appendingPathComponent("OTC_\(stamp).index-v1.json.gz")))
            let indexHash=BGZF.digest(indexBytes)
            let binding=try autoreleasepool { ()throws->BGZF.Binding in
                let stationDirectory=try JSONValue.parse(gunzip(read(directory.appendingPathComponent("OTC_\(stamp).station-index.json.gz"))))
                return try BGZF.binding(stationDirectory,indexHash:indexHash,metaHash:rows["OTC_\(stamp).meta.json"]!,rows:rows,gzi:read(directory.appendingPathComponent("OTC_\(stamp).jsonl.gz.gzi")),stamp:stamp)
            }
            if let expected=files.first(where:{ $0.name==binding.archiveName })?.size,expected != binding.archiveSize { throw OpenTideConstantsError.invalidRelease("BGZF archive size differs from pointer") }
            let cachedIndex=directory.appendingPathComponent("index-v1.json")
            if archiveURL != nil,(!FileManager.default.fileExists(atPath:cachedIndex.path) || (try? SHA256.file(cachedIndex)) != indexHash) { try Cache.atomic(indexBytes,cachedIndex) }
            let index=try JSONValue.parse(consume indexBytes)
            let logical=directory.appendingPathComponent(binding.logicalName)
            let admitted=try authenticate_station_index(index,url:logical,meta:meta,digest:binding.logicalHash,size:binding.logicalSize,bgzf:binding)
            return (binding,admitted)
        }
        let source=BGZF.Source(binding:binding,directory:directory,archiveURL:archiveURL,localArchive:localArchive,io:io)
        let release=try Release(meta:meta,entries:admitted,documents:[:],jsonl:nil,indexPath:nil,files:files,commercialOnly:io.commercialOnly,commercialBasis:io.commercialBasis,historicalOffsetsPolicy:io.historicalOffsetsPolicy,spanSource:source)
        return release
    }
    static func offsetMetadata(_ offsets: JSONValue) throws {
        try check(offsets, _offset_types, "offsets")
        try check(offsets, ["datum": "O"], "offsets")
        if !offsets["datum"].isNull {
            let datum = offsets["datum"]
            try check(datum, _datum_types, "offset datum")
            try check(datum, ["basis": "O", "zero": "T", "zero_name": "T", "chart_datum": "T"], "offset datum")
            guard datum["named"].object.values.allSatisfy({ $0.number?.isFinite == true }) else { throw OpenTideConstantsError.invalidRelease("offset datum named value nonnumeric") }
            for basis in datum["basis"].object.values where !basis.isNull {
                try check(basis, ["kind": "T", "method": "T", "uncertainty_m": "N", "flags": "S"], "offset datum basis")
            }
        }
        for flag in offsets["qc_flags"].array { try check(flag, _qc_flag_types, "offset qc flag"); try checkQcValues(flag["values"]) }
        if !offsets["fallback"].isNull { try check(offsets["fallback"], _fallback_types, "offset fallback") }
    }
    static func nativeOffsetModels(_ document: JSONValue, indexed: Bool = false) throws -> [String: JSONValue] {
        var models: [String: JSONValue] = [:]
        let original = document["subordinate_offsets"]
        if !original.isNull {
            try historical(original)
            if let identity = SubordinateOffsets(original, stationId: document["station_id"].string).offsetId { models[identity] = original }
        }
        guard document.object.keys.contains("subordinate_offset_alternatives") else { return models }
        guard case .array(let alternatives) = document["subordinate_offset_alternatives"], !alternatives.isEmpty else { throw OpenTideConstantsError.invalidRelease("subordinate_offset_alternatives must be nonempty") }
        let sets = Set(document[indexed ? "sets" : "constant_sets"].array.compactMap { $0["set_id"].string })
        for wrapper in alternatives {
            guard case .object = wrapper, Set(wrapper.object.keys) == Set(["offset_id", "offsets"]),
                  let identity = wrapper["offset_id"].string, !identity.isEmpty, models[identity] == nil, !sets.contains(identity) else { throw OpenTideConstantsError.invalidRelease("invalid or duplicate offset alternative identity") }
            let offsets = wrapper["offsets"]
            try historical(offsets)
            guard let reference = offsets["reference_station_id"].string, !reference.isEmpty,
                  ["R", "A"].contains(offsets["height_adjusted_type"].string ?? ""),
                  Set(offsets.object.keys).isSubset(of: Set(_offset_types.keys).union(["datum"])) else { throw OpenTideConstantsError.invalidRelease("invalid offset alternative body") }
            try offsetMetadata(offsets)
            models[identity] = offsets
        }
        return models
    }
    static func predictionProfiles(_ document: JSONValue, models: [String: JSONValue], indexed: Bool = false) throws {
        guard document.object.keys.contains("prediction_profiles") else { return }
        let profiles = document["prediction_profiles"]
        guard case .object = profiles, Set(profiles.object.keys) == Set(["observed-best", "official"]) else { throw OpenTideConstantsError.invalidRelease("invalid prediction_profiles") }
        let sets = Set(document[indexed ? "sets" : "constant_sets"].array.compactMap { $0["set_id"].string })
        for (name, binding) in profiles.object {
            let key = binding.object.keys.contains("offset_id") ? "offset_id" : "set_id"
            guard case .object = binding, Set(binding.object.keys).subtracting(["selection_evidence"]) == Set([key, "selection_status"]),
                  let identity = binding[key].string, !identity.isEmpty,
                  key == "offset_id" ? models[identity] != nil : sets.contains(identity) else { throw OpenTideConstantsError.invalidRelease("invalid prediction profile binding") }
            if binding["selection_status"].string == "measured" {
                guard !binding.object.keys.contains("selection_evidence") || binding["selection_evidence"].string?.isEmpty == false else { throw OpenTideConstantsError.invalidRelease("measured profile needs selection_evidence") }
            } else if binding["selection_status"].string != "unmeasured" || !binding["selection_evidence"].isNull { throw OpenTideConstantsError.invalidRelease("invalid selection status or evidence") }
            if name == "observed-best", key == "set_id", binding[key] != document["recommended_set_id"] { throw OpenTideConstantsError.invalidRelease("observed-best differs from recommended_set_id") }
        }
    }
    static func checkQcValues(_ values: JSONValue) throws {
        if values.object.values.contains(where: { !$0.isNull && $0.number == nil }) { throw OpenTideConstantsError.invalidRelease("qc value nonnumeric") }
    }
    private static func historicalProjectionDigest(_ value: JSONValue) throws -> String {
        func fields(_ value: JSONValue, _ keys: [String]) throws -> [String: JSONValue] {
            guard case .object(let source) = value else { throw OpenTideConstantsError.invalidRelease("invalid historical projection") }
            var result: [String: JSONValue] = [:]
            for key in keys {
                guard let field = source[key] else { throw OpenTideConstantsError.invalidRelease("missing historical projection field") }
                result[key] = field
            }
            return result
        }
        var projected = try fields(value, ["offset_id", "source", "source_type", "source_version", "source_record_id", "qc_status", "reference_station_id", "height_adjusted_type", "time_offset_high_min", "time_offset_low_min", "height_offset_high", "height_offset_low", "datum"])
        projected["vintage"] = .object(try fields(value["vintage"], ["publication_year", "source_lifecycle", "current_validity", "current_accuracy", "removal_events"]))
        let provenance = value["provenance"]
        var sub = try fields(provenance, ["source_manifest_sha256", "book", "annual_table_row", "printed_page", "pdf_page", "raw_row_text"])
        sub["id_crosswalk"] = .object(try fields(provenance["id_crosswalk"], ["legacy_id", "status", "modern_alias_verified"]))
        sub["reference_binding"] = .object(try fields(provenance["reference_binding"], ["noaa_id", "station_id", "mapping_status"]))
        projected["provenance"] = .object(sub)
        var bytes = Data("OTC-HISTORICAL-FIXED-V1\0".utf8)
        func count(_ value: Int) throws {
            guard let n = UInt32(exactly: value) else { throw OpenTideConstantsError.invalidRelease("historical projection too large") }
            bytes.append(contentsOf: (0..<4).reversed().map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) })
        }
        func encode(_ value: JSONValue) throws {
            switch value {
            case .null: bytes.append(90)
            case .bool(let b): bytes.append(b ? 84 : 70)
            case .integer(let n): try encode(.number(Double(n)))
            case .number(let n):
                guard n.isFinite else { throw OpenTideConstantsError.invalidRelease("nonfinite historical number") }
                bytes.append(78); let bits = (n == 0 ? 0.0 : n).bitPattern
                bytes.append(contentsOf: (0..<8).reversed().map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) })
            case .string(let s):
                let text = Array(s.utf8); bytes.append(83); try count(text.count); bytes.append(contentsOf: text)
            case .array(let a):
                bytes.append(65); try count(a.count); for v in a { try encode(v) }
            case .object(let o):
                bytes.append(79); try count(o.count)
                for key in o.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) { try encode(.string(key)); try encode(o[key]!) }
            }
        }
        try encode(.object(projected))
        return SHA256.digest(bytes)
    }
    static func historical(_ d: JSONValue) throws {
        try check(d,_offset_types,"offsets")
        let marked=d.object.keys.contains("offset_id") || d["fallback"]["reason"].string == "historical_offsets" || d["qc_flags"].array.contains { $0["flag"].string == "fallback:historical_offsets" }
        if !marked {
            for row in d["qc_flags"].array { try check(row,_qc_flag_types,"offset qc flag");try checkQcValues(row["values"]) }
        }
        guard marked else { return }
        func require(_ ok: Bool, _ field: String) throws { if !ok { throw OpenTideConstantsError.invalidRelease("invalid historical \(field)") } }
        let atlantic=d["offset_id"].string == "noaa-2020-atlantic-table2-2513"
        try require(atlantic || d["offset_id"].string == "noaa-2020-pacific-table2-517","offset_id")
        let anchor = atlantic ? "b1e50c3627bc23655796779d408e5e6a64118ad067c8a1b7aaf3bac4aadcd160" : "d852f7cc264fd813be51c05fabf7d1981b2db4965a3648da94c0a2dedc5ec185"
        try require(try historicalProjectionDigest(d) == anchor,"fixed profile")
        func text(_ v:JSONValue) -> Bool { v.string?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false }
        func digest(_ v:JSONValue) -> Bool { v.string?.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil }
        func hashes(_ v:JSONValue) -> Bool { !v.array.isEmpty && v.array.allSatisfy(digest) && Set(v.array.compactMap(\.string)).count==v.array.count }
        try require(text(d["licence_id"]),"licence_id")
        try require(d["qc_flags"].array.count==1 && d["qc_flags"].array[0]["flag"].string=="fallback:historical_offsets" && (!d["qc_flags"].array[0].object.keys.contains("reason") || text(d["qc_flags"].array[0]["reason"])),"qc_flags")
        let f=d["fallback"]
        try require(f["reason"].string=="historical_offsets" && (!f.object.keys.contains("basis") || text(f["basis"])) && (!f.object.keys.contains("otc_finding") || text(f["otc_finding"])) && !f.object.keys.contains("preferred_set_id"),"fallback")
        let v=d["vintage"]
        let eq=v["reference_2020_equivalence"].string ?? ""
        try require(["not_checked","matched_at_publisher_precision","disagrees"].contains(eq),"equivalence")
        try require(eq=="not_checked" ? !v.object.keys.contains("reference_2020_equivalence_sha256") : digest(v["reference_2020_equivalence_sha256"]),"equivalence digest")
        let p=d["provenance"]
        try require(hashes(p["input_sha256"]) && (!p.object.keys.contains("acceptance_report_sha256") || digest(p["acceptance_report_sha256"])),"source hashes")
        let cross=p["id_crosswalk"],ref=p["reference_binding"]
        try require(hashes(cross["evidence_sha256"]),"crosswalk")
        try require(ref["station_id"]==d["reference_station_id"] && hashes(ref["evidence_sha256"]),"reference binding")
        guard let raw=p["raw_values_json"].string,let parsed=try? JSONValue.parse(Data(raw.utf8)),case .object=parsed else { throw OpenTideConstantsError.invalidRelease("historical raw_values_json not object") }
    }
    static func read(_ path:URL) throws -> Data {
        do { return try Data(contentsOf:path) } catch { throw OpenTideConstantsError.io("cannot read \(path.path): \(error)",["path":.string(path.path)]) }
    }
    static func gunzip(_ data:Data) throws -> Data {
        var stream=z_stream(); guard inflateInit2_(&stream,31,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else { throw OpenTideConstantsError.invalidRelease("gzip initialization failed") }
        defer { inflateEnd(&stream) }
        return try data.withUnsafeBytes { input in
            stream.next_in=UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress); stream.avail_in=uInt(data.count)
            var result=Data(); var status:Int32=Z_OK
            repeat {
                var chunk=[UInt8](repeating:0,count:65536)
                status=chunk.withUnsafeMutableBufferPointer { out in stream.next_out=out.baseAddress;stream.avail_out=uInt(out.count);return inflate(&stream,Z_NO_FLUSH) }
                result.append(contentsOf:chunk.prefix(chunk.count-Int(stream.avail_out)))
                guard status==Z_OK || status==Z_STREAM_END else { throw OpenTideConstantsError.invalidRelease("invalid gzip") }
            } while status != Z_STREAM_END
            return result
        }
    }
}
internal extension Reader {
    static func validateHeader(_ meta:JSONValue,readerVersion:CanonicalReaderVersion=CanonicalReaderVersion(major:1,minor:0))throws {
        let created = meta["release"]["created"]
        guard created.isNull || created.string != nil else {
            throw OpenTideConstantsError.invalidRelease("created has the wrong type")
        }
        let sourceVersions = meta["release"]["source_versions"]
        if !sourceVersions.isNull {
            guard case .object(let versions) = sourceVersions, versions.values.allSatisfy({ $0.string != nil }) else {
                throw OpenTideConstantsError.invalidRelease("release.source_versions is not an object of strings")
            }
        }
        let fv=meta["format_version"].string ?? ""
        guard fv.range(of:#"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"#,options:.regularExpression) != nil else { throw OpenTideConstantsError.invalidRelease("invalid format version") }
        guard fv.split(separator:".").first=="1" else { throw OpenTideConstantsError.unsupportedFormat("unsupported format \(fv)") }
        do {
            guard let mr=meta["release"]["min_reader_version"].string else { throw OpenTideConstantsError.invalidRelease("min_reader_version missing or wrong type") }
            guard mr.range(of:#"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"#,options:.regularExpression) != nil else { throw OpenTideConstantsError.invalidRelease("invalid min_reader_version") }
            let parts=mr.split(separator:".").compactMap { Int64($0) }
            guard parts.count==2,parts[0]<readerVersion.major || parts[0]==readerVersion.major && parts[1]<=readerVersion.minor else { throw OpenTideConstantsError.readerTooOld("needs reader \(mr); SDK reads \(readerVersion.major).\(readerVersion.minor)") }
        }
    }
    static func documentLookupTables(_ meta:JSONValue)throws->([String:Convention],[String:Licence]) {
        var conventions: [String: Convention] = [:]
        for row in meta["conventions"].array {
            guard let id = row["convention_id"].string else { continue }
            guard conventions[id] == nil else {
                throw OpenTideConstantsError.invalidRelease("duplicate convention")
            }
            conventions[id] = Convention(row)
        }
        var licences:[String:Licence]=[:];for row in meta["licences"].array { let l=try licence(row);if licences[l.licenceId] != nil { throw OpenTideConstantsError.invalidRelease("duplicate licence") };licences[l.licenceId]=l }
        return (conventions,licences)
    }
    static func validateSourceStation(_ d:JSONValue,conventions:[String:Convention],licences:[String:Licence])throws {
        guard d["station_id"].string != nil else { throw OpenTideConstantsError.invalidRelease("station_id missing") }
        let status=d["status"].string ?? "active"
        if !d["status"].isNull && d["status"].string==nil { throw OpenTideConstantsError.invalidRelease("invalid station status") }
        if status=="active" { _ = try station(d,conventions:conventions,licences:licences,kind:nil,recommended:d["recommended_set_id"].string) }
    }
    struct SuppliedStationIndex {
        fileprivate let bytes:Data
        fileprivate init(_ bytes:Data) { self.bytes=bytes }
    }
    static func prepareSuppliedStationIndex(_ bytes:Data)->SuppliedStationIndex { SuppliedStationIndex(bytes) }
    struct AuthenticatedStationIndex {
        let release:Release
        let document:JSONValue
        var nativeEntries:[IndexEntry] { release.entries }
        fileprivate init(release:Release,document:JSONValue) {
            self.release=release;self.document=document
        }
    }
    // Existing stream index source checks, admission, one-pass rebuild and publication.
    static func prepareStreamIndex(_ url:URL,meta:JSONValue,conventions:[String:Convention],licences:[String:Licence],indexPath:URL?,files:[FileInfo],commercialOnly:Bool,commercialBasis:String,historicalOffsetsPolicy:String,logger:((String)->Void)?,supplied:SuppliedStationIndex?=nil)throws->AuthenticatedStationIndex {
        var digest:String?,size:Int64?
        digest=try SHA256.file(url)
        size=(try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.int64Value
        let metaURL=URL(fileURLWithPath:String(url.path.dropLast(6))+".meta.json")
        for source in [url,metaURL] {
            guard let declared=files.first(where:{ $0.name==source.lastPathComponent }) else { continue }
            let actualSize=(try FileManager.default.attributesOfItem(atPath:source.path)[.size] as? NSNumber)?.int64Value
            let actualHash=source==url ? digest:try SHA256.file(source)
            if (declared.size != nil && declared.size != actualSize) || (declared.sha256 != nil && declared.sha256?.lowercased() != actualHash) {
                if let indexPath { try? FileManager.default.removeItem(at:indexPath) }
                throw OpenTideConstantsError.checksumMismatch("checksum mismatch",["file":.string(source.path),"expected":declared.sha256.map(JSONValue.string) ?? .null,"actual":actualHash.map(JSONValue.string) ?? .null])
            }
        }
        if supplied != nil || indexPath.map({ FileManager.default.fileExists(atPath:$0.path) })==true {
            var authenticated:(JSONValue,[IndexEntry])?
            do {
                let doc=try JSONValue.parse(supplied?.bytes ?? read(indexPath!))
                let admitted=try authenticate_station_index(doc,url:url,meta:meta,digest:digest!,size:size!)
                authenticated=(doc,admitted)
            } catch {
                if let indexPath { try? FileManager.default.removeItem(at:indexPath) }
            }
            if let (doc,admitted)=authenticated {
                // A fresh index is used as it is: each line is validated when it is read (Release.rawStation).
                do {
                    let release=try Release(meta:meta,entries:admitted,documents:[:],jsonl:url,indexPath:indexPath,files:files,commercialOnly:commercialOnly,commercialBasis:commercialBasis,historicalOffsetsPolicy:historicalOffsetsPolicy)
                    return AuthenticatedStationIndex(release:release,document:doc)
                } catch {
                    if let indexPath { try? FileManager.default.removeItem(at:indexPath) }
                }
            }
        }
        var entries:[IndexEntry]=[]
        try eachLine(url) { line,offset in
            let d=try JSONValue.parse(line)
            try validateSourceStation(d,conventions:conventions,licences:licences)
            entries.append(IndexEntry.make(d,offset:offset,length:line.count))
        }
        let release=try Release(meta:meta,entries:entries,documents:[:],jsonl:url,indexPath:indexPath,files:files,commercialOnly:commercialOnly,commercialBasis:commercialBasis,historicalOffsetsPolicy:historicalOffsetsPolicy)
        let document:JSONValue = .object(["index_version":.integer(1),"discovery_index_version":.integer(1),"datestamp":.string(String(url.lastPathComponent.dropFirst(4).dropLast(6))),"jsonl":.string(url.lastPathComponent),"jsonl_sha256":.string(digest!),"jsonl_size":.integer(size!),"by":.string("opentideconstants-swift/0.1.1"),"stations":.array(entries.map { release.byId[$0.id]!.summary })])
        if let indexPath {
            do { try Cache.atomic(document.data(),indexPath) }
            catch { logger?("opentideconstants: cannot cache index-v1.json") }
        }
        return AuthenticatedStationIndex(release:release,document:document)
    }
    static func load(_ url:URL,mode:Mode,commercialOnly:Bool,commercialBasis:String,historicalOffsetsPolicy:String,indexPath:URL?=nil,files:[FileInfo]=[],logger:((String)->Void)?=nil)throws->Release {
        let isLines=url.lastPathComponent.hasSuffix(".jsonl")
        var meta:JSONValue,entries:[IndexEntry]=[],docs:[String:JSONValue]=[:]
        if isLines { meta=try JSONValue.parse(read(URL(fileURLWithPath:String(url.path.dropLast(6))+".meta.json"))) }
        else {
            var bytes=try read(url);if url.lastPathComponent.hasSuffix(".gz") { bytes=try gunzip(bytes) }
            (meta,entries,docs)=try releaseRows(JSONValue.parse(bytes))
        }
        try validateHeader(meta)
        let (conventions,licences)=try documentLookupTables(meta)
        if isLines,mode == .stream {
            let index=try prepareStreamIndex(url,meta:meta,conventions:conventions,licences:licences,indexPath:indexPath,files:files,commercialOnly:commercialOnly,commercialBasis:commercialBasis,historicalOffsetsPolicy:historicalOffsetsPolicy,logger:logger)
            return index.release
        }
        func consume(_ d:JSONValue,_ offset:UInt64?,_ length:Int?)throws {
            try validateSourceStation(d,conventions:conventions,licences:licences)
            let id=d["station_id"].string!
            if isLines { entries.append(IndexEntry.make(d,offset:offset,length:length));if mode != .stream { docs[id]=d } }
        }
        if isLines { try eachLine(url) { line,offset in try consume(JSONValue.parse(line),offset,line.count) } }
        else { for d in docs.values { try consume(d,nil,nil) } }
        let release=try Release(meta:meta,entries:entries,documents:docs,jsonl:isLines && mode == .stream ? url:nil,indexPath:indexPath,files:files,commercialOnly:commercialOnly,commercialBasis:commercialBasis,historicalOffsetsPolicy:historicalOffsetsPolicy)
        return release
    }
}
