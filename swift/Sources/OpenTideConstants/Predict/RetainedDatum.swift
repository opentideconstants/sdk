import Foundation

// Private authentication of legacy retained source bindings, separate from encode_cache_json.
internal enum RetainedDatum {
    struct Candidate { let value: Double; let raw: JSONValue }
    struct MonthlyProfile {
        let offsetId: String
        let model: ConstantSet
        let source: JSONValue
        let candidate: JSONValue
        let msl: Double
        let days: Int
        let end: Date
    }
    struct Anchor { let key: String; let value: Double; let candidate: JSONValue }
    static let excluded = Set(["mn", "gt", "dhq", "dlq", "hwi", "lwi"])
    static func scalarLess(_ first: String, _ second: String) -> Bool {
        first.unicodeScalars.lexicographicallyPrecedes(second.unicodeScalars) { $0.value < $1.value }
    }
    static func text(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .integer(let value): return String(value)
        case .number(let value):
            if value == 0 { return value.sign == .minus ? "-0.0" : "0.0" }
            let parts = String(abs(value)).lowercased().split(separator: "e")
            let mantissa = parts[0].split(separator: ".")
            var digits = mantissa.joined()
            var point = mantissa[0].count + (parts.count == 2 ? Int(parts[1])! : 0)
            while digits.first == "0" { digits.removeFirst(); point -= 1 }
            while digits.last == "0" { digits.removeLast() }
            let body: String
            if point > -4 && point <= 16 {
                if point <= 0 { body = "0." + String(repeating: "0", count: -point) + digits }
                else if point >= digits.count { body = digits + String(repeating: "0", count: point - digits.count) + ".0" }
                else {
                    let split = digits.index(digits.startIndex, offsetBy: point)
                    body = digits[..<split] + "." + digits[split...]
                }
            } else {
                let exponent = point - 1
                body = String(digits.prefix(1)) + (digits.count > 1 ? "." + digits.dropFirst() : "") + "e" + (exponent < 0 ? "-" : "+") + String(format: "%02d", abs(exponent))
            }
            return (value < 0 ? "-" : "") + body
        case .string(let value):
            var result = "\""
            for scalar in value.unicodeScalars {
                switch scalar.value {
                case 8: result += "\\b"
                case 12: result += "\\f"
                case 10: result += "\\n"
                case 13: result += "\\r"
                case 9: result += "\\t"
                case 0..<32: result += String(format: "\\u%04x", scalar.value)
                case 34: result += "\\\""
                case 92: result += "\\\\"
                default: result.unicodeScalars.append(scalar)
                }
            }
            return result + "\""
        case .array(let values): return "[" + values.map(text).joined(separator: ",") + "]"
        case .object(let values):
            let keys = values.keys.sorted(by: scalarLess)
            return "{" + keys.map { text(.string($0)) + ":" + text(values[$0]!) }.joined(separator: ",") + "}"
        }
    }
    static func digest(_ value: JSONValue) -> String { SHA256.digest(Data(text(value).utf8)) }
    // Python compares parsed numeric values by value while its JSON hash retains
    // integer/float class. Keep these separate for source semantic guards.
    static func same(_ first: JSONValue, _ second: JSONValue) -> Bool {
        switch (first, second) {
        case (.string(let a), .string(let b)): return a.unicodeScalars.elementsEqual(b.unicodeScalars)
        case (.integer(let a), .number(let b)), (.number(let b), .integer(let a)): return Int64(exactly: b) == a
        case (.bool(let a), .integer(let b)), (.integer(let b), .bool(let a)): return b == (a ? 1 : 0)
        case (.bool(let a), .number(let b)), (.number(let b), .bool(let a)): return b == (a ? 1 : 0)
        case (.array(let a), .array(let b)): return a.count == b.count && zip(a, b).allSatisfy { same($0, $1) }
        case (.object(let a), .object(let b)):
            guard a.count == b.count else { return false }
            return zip(a.keys.sorted(by: scalarLess), b.keys.sorted(by: scalarLess)).allSatisfy { first, second in
                first.unicodeScalars.elementsEqual(second.unicodeScalars) && same(a[first]!, b[second]!)
            }
        default: return first == second
        }
    }
    static func validHash(_ value: JSONValue) -> Bool {
        guard let value = value.string else { return false }
        return value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func owns(_ source: JSONValue, _ model: JSONValue) -> Bool {
        source["published_set_ids"].array.contains(model["set_id"]) && ["source_record_id", "source_version", "source_model"].allSatisfy { source[$0] == model[$0] }
    }
    static func month(_ text: String?) -> Date? {
        guard let text, text.count == 10 else { return nil }
        return try? parseTime(text + "T00:00:00Z")
    }
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }
    static func monthlyProfiles(_ station: Station) -> [MonthlyProfile] {
        var profiles: [String: MonthlyProfile] = [:], ambiguous = Set<String>()
        for source in station.raw["source_records"].array {
            guard let modelSource = ["ticon": "ticon-4", "gesla": "gesla-fit"][source["source"].string ?? ""] else { continue }
            for candidate in source["retained_datums"].array {
                let binding = candidate["input_binding"]
                guard candidate["kind"].string == "observed", candidate["method"].string == "monthly_tabulation",
                      candidate["units"].string == "m", candidate["uncertainty_m"].isNull,
                      candidate["frame"]["kind"].string == "gauge_zero",
                      let setId = candidate["set_id"].string, let model = station.constantSet(setId: setId),
                      model.source == modelSource, model.quantity == .waterLevel, owns(source, model.raw),
                      candidate["source_record_id"] == source["source_record_id"],
                      binding["station_id"].string == station.stationId, binding["set_id"].string == setId,
                      binding["source_record_id"] == source["source_record_id"],
                      same(binding["time_base"], model.raw["time_base"]), same(binding["fit_segment"], model.raw["fit_segment"]),
                      ["zero", "zero_name", "msl_offset_m"].allSatisfy({ binding["original_zero"].object[$0] == .null }),
                      ["member_sha256", "fit_sha256"].allSatisfy({ validHash(binding[$0]) }) else { continue }
                let window = candidate["window"]
                guard let start = month(window["start"].string), let end = month(window["end"].string),
                      calendar.component(.day, from: start) == 1,
                      let next = calendar.date(byAdding: .month, value: 1, to: start),
                      calendar.date(byAdding: .day, value: -1, to: next) == end,
                      let startString = window["start"].string,
                      candidate["basis"]["counted_months"] == .array([.string(String(startString.prefix(7)))]),
                      let msl = candidate["values"]["msl"].number, msl.isFinite else { continue }
                var identity: [String: JSONValue] = ["set_id": .string(setId), "window": window]
                for key in ["source", "source_record_id", "source_version", "source_model"] { identity[key] = source[key] }
                for key in ["member_sha256", "fit_sha256"] { identity[key] = binding[key] }
                let handle = station.stationId + "/observed-monthly/" + digest(.object(identity))
                if let previous = profiles[handle], !same(previous.candidate, candidate) { ambiguous.insert(handle) }
                profiles[handle] = MonthlyProfile(offsetId: handle, model: model, source: source, candidate: candidate, msl: msl, days: calendar.dateComponents([.day], from: start, to: end).day!, end: end)
            }
        }
        return profiles.values.filter { !ambiguous.contains($0.offsetId) }.sorted {
            if $0.days != $1.days { return $0.days > $1.days }
            if $0.end != $1.end { return $0.end > $1.end }
            let first = $0.model.setId != station.raw["recommended_set_id"].string
            let second = $1.model.setId != station.raw["recommended_set_id"].string
            if first != second { return !first }
            return $0.model.setId < $1.model.setId
        }
    }
    static func monthlyDatum(_ profile: MonthlyProfile, context: inout PredictionContext) -> JSONValue {
        let candidate = profile.candidate, window = candidate["window"], binding = candidate["input_binding"]
        let flags = ["low", "model mean = this window’s MSL; window \(window["start"].string!) to \(window["end"].string!) disclosed; not a tidal-epoch datum", "never default; explicit offset_id only", "offset_id " + profile.offsetId, "source member SHA256 " + binding["member_sha256"].string!, "source fit SHA256 " + binding["fit_sha256"].string!] + candidate["reliability"]["limitations"].array.compactMap(\.string)
        let provenance: JSONValue = .object(["kind": .string("observed"), "method": .string("monthly_observed_msl_binding"), "uncertainty_m": .null, "flags": .array(flags.map(JSONValue.string)), "_retained": .bool(true), "_retained_mean": .bool(true)])
        var named: [String: JSONValue] = [:]
        for (key, value) in candidate["values"].object where !excluded.contains(key) {
            if let value = value.number, value.isFinite { named[key] = .number(value - profile.msl) }
        }
        context.selectedOffsetId = profile.offsetId
        context.datumMethod = "monthly_observed_msl_binding"
        context.datumFlags = flags
        return .object(["zero": .string("harmonic_mean"), "named": .object(named), "basis": .object(named.mapValues { _ in provenance })])
    }
    static func publishedAnchor(_ station: Station, constants: ConstantSet, table: JSONValue, fields: JSONValue, epoch: String) -> Anchor? {
        func seconds(_ value: JSONValue) -> Double? {
            guard let text = value.string, text.range(of: #"(Z|[+-][0-9]{2}:?[0-9]{2})$"#, options: .regularExpression) != nil,
                  let date = try? parseTime(text) else { return nil }
            return floor(date.timeIntervalSince1970)
        }
        let years = epoch.split(separator: "-", omittingEmptySubsequences: false)
        guard years.count == 2, let firstYear = Int(years[0]), let lastYear = Int(years[1]),
              (1...9999).contains(firstYear), (1...9998).contains(lastYear),
              let start = month(String(format: "%04d-01-01", firstYear)),
              let end = month(String(format: "%04d-01-01", lastYear + 1)) else { return nil }
        let model = constants.raw, modelHash = digest(constants.raw)
        for key in ["MTL", "MHW", "MLW", "MHHW", "MLLW"] {
            guard let published = table[key].number, published.isFinite, fields[key]["name"].string == key,
                  fields[key]["value"].number == published else { continue }
            let method = ["MHHW", "MLLW"].contains(key) ? "sdk_harmonic_extremes_monthly_tidal_day_means_v1" : "sdk_harmonic_extremes_event_means_v1"
            var candidates: [Anchor] = []
            for source in station.raw["source_records"].array {
                let sourceName = ["ticon": "ticon-4", "gesla": "gesla-fit"][source["source"].string ?? ""] ?? source["source"].string
                guard sourceName == model["source"].string, owns(source, model) else { continue }
                for candidate in source["retained_datums"].array {
                    let binding = candidate["input_binding"], window = candidate["window"]
                    guard candidate["kind"].string == "computed", candidate["method"].string == method,
                          candidate["units"].string == "m", candidate["reliability"]["limitations"].array.contains(.string("published_anchor_alignment_only")),
                          candidate["frame"]["kind"].string == "harmonic_mean", candidate["source_record_id"] == source["source_record_id"],
                          candidate["set_id"] == model["set_id"], binding["set_id"] == model["set_id"],
                          binding["constant_set_sha256"].string == modelHash, binding["algorithm"].string == "otc-predict-1",
                          binding["convention_id"] == model["convention_id"], binding["astro_table_id"] == constants.convention.raw["astro_table_id"],
                          ["request_sha256", "results_sha256", "native_sha256", "binary_sha256"].allSatisfy({ validHash(binding[$0]) }),
                          let value = candidate["values"][key.lowercased()].number, value.isFinite,
                          seconds(window["start"]) == start.timeIntervalSince1970,
                          seconds(window["end"]) == end.timeIntervalSince1970 else { continue }
                    candidates.append(Anchor(key: key, value: value, candidate: candidate))
                }
            }
            if let first = candidates.first { return candidates.allSatisfy { $0.value == first.value } ? first : nil }
        }
        return nil
    }
    static func publishedMSL(_ station: Station, constants: ConstantSet?, raw: JSONValue) -> JSONValue {
        guard let constants, constants.quantity == .waterLevel else { return raw }
        var named = raw["named"].object, basis = raw["basis"].object
        var additions: [String: [Candidate]] = [:], supersededAdditions: [String: [Candidate]] = [:]
        let endpoint = "https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/"
        let heights = Set(["stnd", "navd88", "vivd09", "msl", "mhhw", "mhw", "mtl", "dtl", "mlw", "mllw", "hat", "lat", "mhwn", "mlwn", "mhws", "mlws"])
        for source in station.raw["source_records"].array {
            guard source["source"].string == "noaa", let id = source["source_record_id"].string,
                  !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
            let metadata = source["original_metadata"]
            for candidate in source["retained_datums"].array {
                let binding = candidate["input_binding"], frame = candidate["frame"], proof = candidate["basis"]
                let superseded = binding["source_url"].string == endpoint + id + "/supersededdatums.json?units=metric"
                let resource = superseded ? "supersededdatums" : "datums"
                guard candidate["kind"].string == "published", candidate["units"].string == "m",
                      candidate["source_record_id"].string == id, frame["kind"].string == "gauge_zero",
                      frame["name"].string == "STND", frame["tie_status"].string == "source_declared",
                      let epoch = proof["epoch"].string, !epoch.isEmpty, validHash(binding["sha256"]),
                      binding["source_url"].string == endpoint + id + "/" + resource + ".json?units=metric" else { continue }
                let sourceMetadata = proof["source_metadata"]
                if superseded && (proof["historical"].bool != true || binding["source_resource"].string != resource || binding["identity_station_id"].string != id || sourceMetadata["self"].string != endpoint + id + "/supersededdatums.json" || sourceMetadata["units"].string != "meters" || sourceMetadata["epoch"].string != epoch) { continue }
                let values = candidate["values"], fields = proof["source_fields"]
                var table = values
                let response = metadata[resource + "_response_json"]
                if response.isNull {
                    if !validHash(binding["receipt_sha256"]) { continue }
                } else {
                    guard let response = response.string, SHA256.digest(Data(response.utf8)) == binding["sha256"].string,
                          metadata[resource + "_response_sha256"] == binding["sha256"],
                          let body = try? JSONValue.parse(Data(response.utf8)), case .object = body,
                          body["self"].string == endpoint + id + "/" + resource + ".json", body["units"].string == "meters", body["epoch"].string == epoch else { continue }
                    var rows: [String: JSONValue] = [:]
                    for row in body["datums"].array { if let name = row["name"].string { rows[name] = row["value"] } }
                    table = .object(rows)
                }
                var anchor: Anchor?
                let msl: Double
                if table["MSL"].isNull {
                    guard let selected = publishedAnchor(station, constants: constants, table: table, fields: fields, epoch: epoch), let value = table[selected.key].number else { continue }
                    anchor = selected; msl = value
                } else {
                    guard let value = table["MSL"].number, value.isFinite,
                          !response.isNull || fields["MSL"]["value"].number == value else { continue }
                    msl = value
                }
                guard let identity = try? JSONValue.parse(Data((metadata["identity_binding_json"].string ?? "{}").utf8)) else { continue }
                let model = constants.raw, original = identity["original_inventory_source_tuple"]
                let sameGauge = (model["source"].string == "noaa" && model["source_record_id"].string == id) || (identity["same_gauge_asserted"].bool == true && original["source"].string == "gesla" && model["source"].string == "gesla-fit" && ["source_record_id", "source_version"].allSatisfy { original[$0] == model[$0] })
                var flags = [superseded || !sameGauge ? "low" : "medium", "bound via published MSL; assumes model mean = agency MSL (epoch \(epoch))"]
                if let anchor {
                    let b = anchor.candidate["input_binding"]
                    flags = ["low", "aligned via published \(anchor.key) (\(epoch)); model-computed \(anchor.key) matched", "assumes published and modeled tidal anchors coincide; no surveyed tie or accuracy asserted", "never default; explicit named datum only", "model anchor set \(constants.setId); model SHA256 \(b["constant_set_sha256"].string!)", "model anchor request SHA256 \(b["request_sha256"].string!); results SHA256 \(b["results_sha256"].string!)"]
                }
                if superseded { flags += ["superseded NOAA epoch\(epoch.replacingOccurrences(of: "-", with: "–")), published", "no current-epoch or current-profile tie is asserted", "never default; explicit named datum only"] }
                if !sameGauge { flags.append("different-model binding; no same-gauge or surveyed frame tie asserted") }
                if anchor == nil && raw["basis"]["msl"]["epoch"].string != epoch { flags.append("model and agency MSL epochs differ or model epoch is unknown") }
                let mean = raw["zero"].string == "harmonic_mean" ? 0.0 : raw["msl_offset_m"].number
                for (key, value) in values.object {
                    let name = key.lowercased(), field = fields[key]
                    if superseded && name != "stnd" { continue }
                    if anchor != nil && !["stnd", "navd88"].contains(name) { continue }
                    guard heights.contains(name), named[name] == nil, let value = value.number, value.isFinite,
                          field["name"].string == key, field["value"].number == value, table[key].number == value else { continue }
                    var b: [String: JSONValue] = ["kind": .string("published"), "method": .string(anchor == nil ? "published_msl_binding" : "published_anchor_binding"), "source_name": .string("NOAA " + id), "epoch": .string(epoch), "uncertainty_m": .null, "flags": .array(flags.map(JSONValue.string)), "_retained": .bool(true), "_retained_mean": .bool(mean == nil)]
                    if let anchor { b["data_span"] = anchor.candidate["window"] }
                    let addition = Candidate(value: value - msl + (anchor?.value ?? 0) + (mean ?? 0), raw: .object(b))
                    if superseded { supersededAdditions[name, default: []].append(addition) }
                    else { additions[name, default: []].append(addition) }
                }
            }
        }
        func preferred(_ candidates: [Candidate]) -> [Candidate] {
            let direct = candidates.filter { $0.raw["method"].string == "published_msl_binding" }
            return direct.isEmpty ? candidates : direct
        }
        for (key, all) in additions { let candidates = preferred(all); if candidates.count == 1 { named[key] = .number(candidates[0].value); basis[key] = candidates[0].raw } }
        if named["stnd"] == nil && additions["stnd", default: []].isEmpty {
            let candidates = preferred(supersededAdditions["stnd", default: []])
            if candidates.count == 1 { named["stnd"] = .number(candidates[0].value); basis["stnd"] = candidates[0].raw }
        }
        var result = raw.object; result["named"] = .object(named); result["basis"] = .object(basis)
        return .object(result)
    }
    static func observedCandidates(_ station: Station, constants: ConstantSet?) -> [String: [Candidate]] {
        guard let constants else { return [:] }
        let model = constants.raw, datum = model["datum"], provenance = model["provenance"], convention = constants.convention.raw
        guard model["source"].string == "gesla-fit", model["quantity"].string == "water_level",
              let zero = datum["msl_offset_m"].number, zero.isFinite, case .object = model["time_base"],
              let published = model["time_base"]["published"].string, !published.isEmpty,
              convention["phase_reference"].string == "greenwich_utc", convention["v0_model"].string == "schureman_tcd",
              convention["nodal_handling"].string == "f_u_at_prediction" else { return [:] }
        let modelHash = digest(model), fields = ["constant_set_sha256", "model_tcd_sha256", "source_candidate_sha256"]
        var additions: [String: [Candidate]] = [:]
        for source in station.raw["source_records"].array {
            guard source["source"].string == "gesla", owns(source, model) else { continue }
            for candidate in source["retained_datums"].array {
                let proof = candidate["input_binding"], frame = candidate["frame"]
                guard candidate["kind"].string == "observed", candidate["method"].string == "first_reduction",
                      candidate["units"].string == "m", frame["kind"].string == "gauge_zero",
                      candidate["set_id"] == model["set_id"], candidate["source_record_id"] == source["source_record_id"],
                      candidate["uncertainty_m"].isNull,
                      (fields + ["fit_sha256", "tcd_sha256", "member_sha256"]).allSatisfy({ proof[$0].string?.count == 64 }),
                      proof["constant_set_sha256"].string == modelHash,
                      proof["station_id"].string == station.stationId, proof["set_id"] == model["set_id"],
                      proof["source_record_id"] == source["source_record_id"], provenance["input_sha256"].array.contains(proof["member_sha256"]),
                      proof["model_tcd_sha256"] == provenance["tcd_sha256"], proof["model_tcd_sha256"] == convention["tables_sha256"],
                      same(proof["time_base"], model["time_base"]), same(proof["fit_segment"], model["fit_segment"]),
                      ["zero", "zero_name", "msl_offset_m"].allSatisfy({ proof["original_zero"].object[$0] != nil && same(proof["original_zero"][$0], datum[$0]) }) else { continue }
                var original = candidate.object, originalProof = proof.object
                for field in fields { originalProof.removeValue(forKey: field) }
                original["input_binding"] = .object(originalProof)
                guard digest(.object(original)) == proof["source_candidate_sha256"].string,
                      source["retained_datums"].array.contains(where: { same($0, .object(original)) }) else { continue }
                let window = candidate["window"], months = candidate["basis"]["counted_months"].array.compactMap(\.string)
                guard !months.isEmpty, months == Array(Set(months)).sorted(),
                      let first = month(months[0] + "-01"), let last = month(months[months.count - 1] + "-01"),
                      let next = calendar.date(byAdding: .month, value: 1, to: last),
                      month(window["start"].string) == first, month(window["end"].string) == calendar.date(byAdding: .day, value: -1, to: next) else { continue }
                var local = candidate.object, reliability = candidate["reliability"].object
                let flags = candidate["reliability"]["limitations"].array + [.string("observed gauge_zero converted using authenticated own-model zero; no surveyed tie asserted"), .string("observed window \(window["start"].string!) to \(window["end"].string!)")]
                reliability["limitations"] = .array(flags); local["reliability"] = .object(reliability); local["_observed_bound"] = .bool(true)
                for (key, value) in candidate["values"].object {
                    if let value = value.number, value.isFinite { additions[key, default: []].append(Candidate(value: value, raw: .object(local))) }
                }
            }
        }
        return additions
    }
    static func ticonMSL(_ station: Station, constants: ConstantSet?, raw: JSONValue) -> JSONValue {
        guard let constants, constants.source == "ticon-4", constants.quantity == .waterLevel,
              constants.raw["datum"]["msl_offset_m"].isNull, case .object = constants.raw["time_base"],
              let published = constants.raw["time_base"]["published"].string, !published.isEmpty else { return raw }
        let model = constants.raw
        var named = raw["named"].object, basis = raw["basis"].object, additions: [String: [Candidate]] = [:]
        for source in station.raw["source_records"].array {
            guard source["source"].string == "ticon", owns(source, model) else { continue }
            for candidate in source["retained_datums"].array {
                let proof = candidate["input_binding"]
                guard candidate["kind"].string == "observed", candidate["method"].string == "first_reduction",
                      candidate["units"].string == "m", candidate["frame"]["kind"].string == "gauge_zero",
                      candidate["set_id"] == model["set_id"], candidate["source_record_id"] == source["source_record_id"],
                      candidate["uncertainty_m"].isNull, proof["station_id"].string == station.stationId,
                      proof["set_id"] == model["set_id"], proof["source_record_id"] == source["source_record_id"],
                      same(proof["time_base"], model["time_base"]), same(proof["fit_segment"], model["fit_segment"]),
                      ["zero", "zero_name", "msl_offset_m"].allSatisfy({ proof["original_zero"].object[$0] == .null }),
                      ["member_sha256", "fit_sha256"].allSatisfy({ validHash(proof[$0]) }),
                      let msl = candidate["values"]["msl"].number, msl.isFinite else { continue }
                let flags = ["low", "assumes model mean = observed MSL (TICON same-frame), not an exact tie", "never default; explicit named datum only"] + candidate["reliability"]["limitations"].array.compactMap(\.string)
                for key in ["mhhw", "mllw"] {
                    guard named[key] == nil, let value = candidate["values"][key].number, value.isFinite else { continue }
                    let b: JSONValue = .object(["kind": .string("observed"), "method": .string("ticon_observed_msl_binding"), "source_name": .string("TICON " + source["source_record_id"].string!), "data_span": candidate["window"], "uncertainty_m": .null, "flags": .array(flags.map(JSONValue.string)), "_retained": .bool(true), "_retained_mean": .bool(true)])
                    additions[key, default: []].append(Candidate(value: value - msl, raw: b))
                }
            }
        }
        for (key, candidates) in additions where candidates.count == 1 { named[key] = .number(candidates[0].value); basis[key] = candidates[0].raw }
        var result = raw.object; result["named"] = .object(named); result["basis"] = .object(basis)
        return .object(result)
    }
    static func chsMWL(_ release: Release, station: Station, constants: ConstantSet?, raw: JSONValue) -> JSONValue {
        guard let constants, constants.quantity == .waterLevel, raw["named"].object["llwlt"] == nil else { return raw }
        let types = ["mwl": "5cec2eba3d0f4a04cc64d5d2", "llwlt": "5cec2eba3d0f4a04cc64d5d3"]
        var bridges: [Candidate] = []
        for source in station.raw["source_records"].array {
            guard source["source"].string == "chs-iwls", let id = source["source_record_id"].string, !id.isEmpty else { continue }
            if release.commercialOnly && release.licById[source["licence_id"].string ?? ""]?.commercialUse != true { continue }
            let metadata = source["original_metadata"], inputs = source["provenance"]["input_sha256"].array
            let url = "https://api-iwls.dfo-mpo.gc.ca/api/v1/stations/" + id + "/metadata"
            guard let response = metadata["metadata_response_json"].string,
                  SHA256.digest(Data(response.utf8)) == metadata["metadata_response_sha256"].string,
                  inputs.contains(metadata["metadata_response_sha256"]), metadata["metadata_response_url"].string == url,
                  let body = try? JSONValue.parse(Data(response.utf8)), case .object = body,
                  body["id"].string == id, body["code"] == metadata["station_code"], case .array(let rows) = body["heights"] else { continue }
            var pair: [String: [Candidate]] = ["mwl": [], "llwlt": []]
            for candidate in source["retained_datums"].array {
                let proof = candidate["input_binding"], basis = candidate["basis"], sourceResponse = proof["source_response"]
                let registry = proof["height_type_registry"], units = proof["unit_registry"], frame = candidate["frame"]
                let heightType = registry["height_type"], phenomenon = units["phenomenon"]
                guard candidate["kind"].string == "published", candidate["units"].string == "m",
                      candidate["source_record_id"].string == id, candidate["uncertainty_m"].isNull,
                      frame["kind"].string == "unknown", frame["tie_status"].string == "unknown",
                      basis["epoch"].isNull, basis["reference"].isNull, basis["source_licence_id"] == source["licence_id"],
                      sourceResponse["sha256"] == metadata["metadata_response_sha256"], sourceResponse["source_url"].string == url,
                      sourceResponse["source_field"].string == "heights", case .integer(let index) = sourceResponse["source_row_index"],
                      index >= 0, index < rows.count, inputs.contains(registry["sha256"]), inputs.contains(units["sha256"]),
                      phenomenon["unit"].string == "m", phenomenon["code"].string == "wl", heightType["phenomenonId"] == phenomenon["id"] else { continue }
                let row = rows[Int(index)]
                guard case .object = row, same(row, basis["source_fields"]) else { continue }
                for (key, type) in types {
                    if basis["source_name"].string == key.uppercased(), heightType["code"].string == key.uppercased(),
                       heightType["id"].string == type, row["heightTypeId"].string == type,
                       let value = candidate["values"][key].number, value.isFinite, row["value"].number == value {
                        pair[key, default: []].append(Candidate(value: value, raw: candidate))
                    }
                }
            }
            guard pair.values.allSatisfy({ $0.count == 1 }) else { continue }
            let mwl = pair["mwl"]![0], target = pair["llwlt"]![0]
            guard same(mwl.raw["frame"], target.raw["frame"]) else { continue }
            var flags = ["low", "bound via CHS MWL; assumes model mean = CHS MWL; frame/epoch undeclared by CHS", "never default; explicit named datum only"]
            for candidate in [mwl.raw, target.raw] {
                flags += candidate["reliability"]["limitations"].array.compactMap(\.string)
                if let rights = candidate["basis"]["rights_limitation"].string, !rights.isEmpty { flags.append(rights) }
                flags.append("CHS source " + id + "; candidate SHA256 " + digest(candidate))
            }
            var seen = Set<String>()
            flags = flags.filter { !$0.isEmpty && seen.insert($0).inserted }
            let mean = raw["zero"].string == "harmonic_mean" ? 0.0 : raw["msl_offset_m"].number
            bridges.append(Candidate(value: target.value - mwl.value + (mean ?? 0), raw: .object(["kind": .string("published"), "method": .string("chs_mwl_binding"), "source_name": .string("CHS " + (body["code"].string ?? "")), "epoch": .null, "uncertainty_m": .null, "flags": .array(flags.map(JSONValue.string)), "_retained": .bool(true), "_retained_mean": .bool(mean == nil)])))
        }
        guard bridges.count == 1 else { return raw }
        var result = raw.object, named = raw["named"].object, basis = raw["basis"].object
        named["llwlt"] = .number(bridges[0].value); basis["llwlt"] = bridges[0].raw
        result["named"] = .object(named); result["basis"] = .object(basis)
        return .object(result)
    }
    static func ownSeriesSTND(_ station: Station, constants: ConstantSet?, raw: JSONValue) -> JSONValue {
        guard let constants, constants.source == "gesla-fit", constants.quantity == .waterLevel,
              raw["named"].object["stnd"] == nil, raw["zero"].isNull || raw["zero"].string == "gauge_zero",
              raw["zero_name"].isNull || raw["zero_name"].string == "Station Datum",
              let zero = raw["msl_offset_m"].number, zero.isFinite else { return raw }
        let model = constants.raw, labels = ["Station Datum", "USGS Station Datum (see station page for tie to geocentric datum)"]
        var matches: [JSONValue] = []
        for source in station.raw["source_records"].array {
            guard source["source"].string == "gesla", owns(source, model) else { continue }
            let metadata = source["original_metadata"]
            guard let label = metadata["DATUM INFORMATION"].string, labels.contains(label),
                  metadata["FILE NAME"] == model["source_record_id"], validHash(metadata["original_member_sha256"]),
                  model["provenance"]["input_sha256"].array.contains(metadata["original_member_sha256"]),
                  let header = try? JSONValue.parse(Data((metadata["original_row_json"].string ?? "{}").utf8)),
                  case .object = header, header["DATUM INFORMATION"].string == label, header["FILE NAME"] == model["source_record_id"] else { continue }
            var flags = ["OWN-SERIES " + label + "; authenticated GESLA series origin", "NOAA STND or surveyed-plane equivalence is not established", "uncertainty unproved; no numeric uncertainty asserted", "never default; explicit named datum only", "own series member SHA256 " + metadata["original_member_sha256"].string!]
            if label == labels[1] { flags.append("geocentric tie is not established; source wording retained without inferring a transform") }
            matches.append(.object(["kind": .string("published"), "method": .string("own_series_station_datum"), "source_name": .string("GESLA own series " + source["source_record_id"].string!), "epoch": .null, "uncertainty_m": .null, "_retained": .bool(true), "_retained_mean": .bool(false), "flags": .array(flags.map(JSONValue.string))]))
        }
        guard matches.count == 1 else { return raw }
        var result = raw.object, named = raw["named"].object, basis = raw["basis"].object
        named["stnd"] = .number(0); basis["stnd"] = matches[0]
        result["named"] = .object(named); result["basis"] = .object(basis)
        return .object(result)
    }
    static func validSubordinate(_ release: Release, station: Station, source: JSONValue, candidate: JSONValue, offsets: JSONValue) throws -> Bool {
        let method = candidate["method"].string, frame = candidate["frame"], binding = candidate["input_binding"], basis = candidate["basis"]
        guard ["noaa_subordinate_reference_datums_v1", "noaa_subordinate_mtl_msl_proxy_v1"].contains(method),
              frame["kind"].string == "unknown", frame["name"].string == "NOAA subordinate MLLW", offsets["datum"]["zero_name"].string == "MLLW" else { return false }
        let native = basis["native_offsets"]
        guard ["reference_station_id", "height_adjusted_type", "height_offset_high", "height_offset_low", "time_offset_high_min", "time_offset_low_min"].allSatisfy({ native.object[$0] != nil && same(native[$0], offsets[$0]) }) else { return false }
        if !offsets["source_record_id"].isNull && !["source", "source_record_id", "source_version"].allSatisfy({ offsets[$0] == source[$0] }) { return false }
        let own = binding["published_offsets"], reference = binding["published_reference"]
        guard ["source", "source_record_id", "source_version"].allSatisfy({ own[$0] == source[$0] }),
              reference["native_station_id"] == offsets["reference_station_id"],
              let referenceId = reference["native_station_id"].string, let referenceStation = try release.station(stationId: referenceId),
              referenceStation.raw["source_records"].array.contains(where: { record in
                  record["source"] == reference["source"] && record["source_record_id"] == reference["source_record_id"] && record["retained_datums"].array.contains { datum in
                      datum["kind"].string == "published" && datum["input_binding"]["sha256"] == reference["sha256"] && datum["input_binding"]["source_url"] == reference["source_url"]
                  }
              }), let ownResponse = own["response_json"].string, let referenceResponse = reference["response_json"].string,
              SHA256.digest(Data(ownResponse.utf8)) == own["sha256"].string, SHA256.digest(Data(referenceResponse.utf8)) == reference["sha256"].string,
              let published = try? JSONValue.parse(Data(ownResponse.utf8)), let referenceBody = try? JSONValue.parse(Data(referenceResponse.utf8)),
              case .object = published, case .object = referenceBody,
              let ownSourceId = source["source_record_id"].string, let referenceSourceId = reference["source_record_id"].string else { return false }
        let endpoint = "https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/"
        guard own["source_url"].string == endpoint + ownSourceId + "/tidepredoffsets.json",
              published["refStationId"] == reference["source_record_id"], own["reference_source_record_id"] == reference["source_record_id"],
              referenceBody["self"].string == endpoint + referenceSourceId + "/datums.json", referenceBody["units"].string == "meters",
              basis["reference_epoch"] == referenceBody["epoch"] else { return false }
        let operation = published["heightAdjustedType"].string, factor = operation == "F" ? 0.3048 : 1.0
        guard operation == "R" || operation == "F", offsets["height_adjusted_type"].string == (operation == "F" ? "A" : "R") else { return false }
        for (native, field, scale) in [("height_offset_high", "heightOffsetHighTide", factor), ("height_offset_low", "heightOffsetLowTide", factor), ("time_offset_high_min", "timeOffsetHighTide", 1.0), ("time_offset_low_min", "timeOffsetLowTide", 1.0)] {
            guard let value = published[field].number, let actual = offsets[native].number, abs(value * scale - actual) <= 1e-12 else { return false }
        }
        if method == "noaa_subordinate_mtl_msl_proxy_v1" && (basis["approximation"].string != "approximation: MTL used as MSL proxy, subordinate-derived" || basis["proxy_of"].string != "derived_mtl" || basis["never_default"].bool != true || candidate["reliability"]["status"].string != "low") { return false }
        return true
    }
    static func effective(_ release: Release, station: Station, constants: ConstantSet? = nil, offsets: JSONValue? = nil) throws -> JSONValue {
        let model = constants?.raw ?? .null, raw = (offsets ?? model)["datum"]
        var named = raw["named"].object, basis = raw["basis"].object, additions: [String: [Candidate]] = [:]
        let modelHash = offsets == nil && constants != nil ? digest(model) : ""
        for source in station.raw["source_records"].array {
            for candidate in source["retained_datums"].array {
                guard candidate["kind"].string == "computed", candidate["units"].string == "m",
                      !candidate["reliability"]["limitations"].array.contains(.string("published_anchor_alignment_only")),
                      candidate["source_record_id"] == source["source_record_id"] else { continue }
                if let offsets {
                    guard try validSubordinate(release, station: station, source: source, candidate: candidate, offsets: offsets) else { continue }
                } else {
                    let sourceName = ["ticon": "ticon-4", "gesla": "gesla-fit"][source["source"].string ?? ""] ?? source["source"].string
                    guard constants != nil, candidate["frame"]["kind"].string == "harmonic_mean", candidate["set_id"] == model["set_id"],
                          sourceName == model["source"].string, ["source_record_id", "source_version", "source_model"].allSatisfy({ source[$0] == model[$0] }),
                          candidate["input_binding"]["set_id"] == model["set_id"], candidate["input_binding"]["constant_set_sha256"].string == modelHash else { continue }
                }
                for (key, value) in candidate["values"].object where !excluded.contains(key) && named[key] == nil {
                    if let value = value.number, value.isFinite { additions[key, default: []].append(Candidate(value: value, raw: candidate)) }
                }
            }
        }
        if offsets == nil { for (key, candidates) in observedCandidates(station, constants: constants) where additions[key] == nil { additions[key] = candidates } }
        for (key, candidates) in additions where named[key] == nil && !excluded.contains(key) {
            guard let first = candidates.first else { continue }
            var candidate = first.raw
            if candidates.count != 1 {
                func semantic(_ raw: JSONValue) -> JSONValue { var value = raw.object; value.removeValue(forKey: "input_binding"); return .object(value) }
                guard candidates.allSatisfy({ $0.raw["kind"].string == "computed" && $0.value == first.value && same(semantic($0.raw), semantic(first.raw)) }) else { continue }
                let encoded = candidates.map { text($0.raw) }.sorted(by: scalarLess)
                let provenance = encoded.map { "retained source " + (first.raw["source_record_id"].string ?? "") + "; candidate SHA256 " + SHA256.digest(Data($0.utf8)) }
                candidate = candidates.min { scalarLess(text($0.raw), text($1.raw)) }!.raw
                var fields = candidate.object, reliability = candidate["reliability"].object
                reliability["limitations"] = .array(candidate["reliability"]["limitations"].array + provenance.map(JSONValue.string))
                fields["reliability"] = .object(reliability); candidate = .object(fields)
            }
            let reliability = candidate["reliability"]
            let flags = [reliability["status"].string, candidate["basis"]["approximation"].string].compactMap { $0 }.filter { !$0.isEmpty }.map(JSONValue.string) + reliability["limitations"].array
            named[key] = .number(first.value)
            basis[key] = .object(["kind": candidate["kind"], "method": candidate["method"], "uncertainty_m": candidate["uncertainty_m"], "flags": .array(flags), "data_span": candidate["window"], "_retained": .bool(true), "_retained_mean": .bool(offsets == nil && candidate["_observed_bound"].bool != true)])
        }
        var fields = raw.object; fields["named"] = .object(named); fields["basis"] = .object(basis)
        var result = JSONValue.object(fields)
        if offsets == nil {
            result = ticonMSL(station, constants: constants, raw: publishedMSL(station, constants: constants, raw: result))
            result = ownSeriesSTND(station, constants: constants, raw: chsMWL(release, station: station, constants: constants, raw: result))
        }
        return result
    }
}
