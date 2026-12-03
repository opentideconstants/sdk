import Foundation

public final class Release {
    private let originToken:UUID
    internal let meta:JSONValue
    internal let commercialOnly:Bool
    internal let commercialBasis:String
    public let historicalOffsetsPolicy:String
    internal let convById:[String:Convention]
    internal let licById:[String:Licence]
    internal var entries:[IndexEntry]
    internal var byId:[String:IndexEntry]=[:]
    internal var documents:[String:JSONValue]
    internal let jsonl:URL?
    internal let indexPath:URL?
    private var reader:FileHandle?
    internal var spanSource:(any NativeSpanSource)?
    internal var astroCache:[String:AstroTable]=[:]
    internal var closed=false
    internal var lru:[String:Station]=[:]
    internal var lruOrder:[String]=[]
    public let files:[FileInfo]
    public var datestamp:String { meta["release"]["datestamp"].string! }
    public var created:Date? { try? parseTime(meta["release"]["created"].string) }
    public var formatVersion:String { meta["format_version"].string! }
    public var conceptDoi:String? { meta["release"]["concept_doi"].string }
    public internal(set) var zenodoVersionDoi:String?
    public var sourceVersions:[String:String] { meta["release"]["source_versions"].object.compactMapValues(\.string) }
    public var buildCommit:String? { meta["release"]["build_commit"].string }
    public var changelogUrl:String? { meta["release"]["changelog_url"].string }
    public var citation:String {
        let link=conceptDoi.flatMap { $0.isEmpty ? nil : "https://doi.org/\($0)" } ?? "https://data.opentideconstants.org/OTC_\(datestamp).json"
        let version=zenodoVersionDoi.flatMap { $0.isEmpty ? nil : " (version DOI: https://doi.org/\($0))" } ?? ""
        return "OpenTideConstants contributors (\(datestamp.prefix(4))). OpenTideConstants, release \(datestamp) [Data set]. \(link)\(version)"
    }
    internal struct OriginContext {
        fileprivate let owner:Release
        fileprivate init(_ owner:Release) { self.owner=owner }
        internal func check(_ station:Station)throws->Station { try owner.own(station);return station }
        internal func belongs(to reader:LazyReadContext)->Bool { owner === reader.owner }
    }
    internal func prepareOrigin()->OriginContext { OriginContext(self) }
    internal struct LazyReadContext {
        fileprivate let owner:Release
        fileprivate init(_ owner:Release) { self.owner=owner }
        internal func enforce(_ action:String)throws {
            if action=="close" { owner.close() }
            else if action != "retained_metadata" { try owner.checkOpen() }
        }
        internal func read(_ id:String)throws->JSONValue {
            guard let station=try owner.readStation(id) else {
                if let tombstone=try owner.tombstone(stationId:id) { throw OpenTideConstantsError.stationRemoved("station removed",["tombstone":tombstone.raw]) }
                throw OpenTideConstantsError.stationNotFound("no station \(id)")
            }
            return station.raw
        }
    }
    internal func prepareLazyRead()->LazyReadContext { LazyReadContext(self) }
    internal struct SourceComparisonContext {
        fileprivate let owner:Release
        fileprivate let entry:IndexEntry
        fileprivate init(owner:Release,entry:IndexEntry) { self.owner=owner;self.entry=entry }
        internal func compare(_ row:JSONValue)throws->JSONValue {
            do { try owner.compare_station_source(entry,row);return row }
            catch { if let path=owner.indexPath { try? FileManager.default.removeItem(at:path) };throw error }
        }
    }
    internal func prepareSourceComparison(stationId:String)throws->SourceComparisonContext {
        try checkOpen()
        guard let entry=byId[stationId] else { throw OpenTideConstantsError.stationNotFound("no station \(stationId)") }
        return SourceComparisonContext(owner:self,entry:entry)
    }
    internal struct PreparedFields {
        let originToken:UUID
        let meta:JSONValue
        let commercialOnly:Bool
        let commercialBasis:String
        let historicalOffsetsPolicy:String
        let convById:[String:Convention]
        let licById:[String:Licence]
        let entries:[IndexEntry]
        let byId:[String:IndexEntry]
        let documents:[String:JSONValue]
        let jsonl:URL?
        let indexPath:URL?
        let files:[FileInfo]
        fileprivate let reader:FileHandle?
        fileprivate let spanSource:(any NativeSpanSource)?
        let astroCache:[String:AstroTable]
        let closed:Bool
        let lru:[String:Station]
        let lruOrder:[String]
        let zenodoVersionDoi:String?
    }
    // Validation/index producers remain the original constructor, before this phase.
    // The new state owns its token, caches and independently opened native reader.
    internal static func prepareMaterialization(from source:Release)throws->PreparedFields {
        try source.checkOpen()
        let originToken=UUID()
        let reader=try source.jsonl.map { try FileHandle(forReadingFrom:$0) }
        return PreparedFields(originToken:originToken,meta:source.meta,commercialOnly:source.commercialOnly,
            commercialBasis:source.commercialBasis,historicalOffsetsPolicy:source.historicalOffsetsPolicy,
            convById:source.convById,licById:source.licById,entries:source.entries,byId:source.byId,
            documents:source.documents,jsonl:source.jsonl,indexPath:source.indexPath,files:source.files,
            reader:reader,spanSource:try source.spanSource?.reopened(),astroCache:[:],closed:false,lru:[:],lruOrder:[],zenodoVersionDoi:source.zenodoVersionDoi)
    }
    internal struct ValidatedLinks {
        let conventions:[String:Convention]
        let licences:[String:Licence]
        let entries:[IndexEntry]
        let byId:[String:IndexEntry]
        fileprivate init(conventions:[String:Convention],licences:[String:Licence],entries:[IndexEntry],byId:[String:IndexEntry]) {
            self.conventions=conventions;self.licences=licences;self.entries=entries;self.byId=byId
        }
    }
    // The original constructor's validation and kind resolution, before resource acquisition.
    internal static func validateLinks(meta:JSONValue,entries:[IndexEntry],commercialBasis:String,historicalOffsetsPolicy:String)throws->ValidatedLinks {
        guard ["strict","as_published_upstream"].contains(commercialBasis),["fallback","exclude"].contains(historicalOffsetsPolicy) else { throw OpenTideConstantsError.invalidArgument("invalid policy") }
        guard let stamp=meta["release"]["datestamp"].string,Cache.validStamp(stamp) else { throw OpenTideConstantsError.invalidRelease("invalid datestamp") }
        _ = try parseTime(meta["release"]["created"].string)
        guard meta["release"]["source_versions"].object.values.allSatisfy({ $0.string != nil }) else { throw OpenTideConstantsError.invalidRelease("source_versions wrong type") }
        var conv:[String:Convention]=[:],lic:[String:Licence]=[:]
        for row in meta["conventions"].array { guard let id=row["convention_id"].string,conv[id]==nil else { throw OpenTideConstantsError.invalidRelease("duplicate/missing convention") };conv[id]=Convention(row) }
        for row in meta["licences"].array { let l=try Reader.licence(row);guard lic[l.licenceId]==nil else { throw OpenTideConstantsError.invalidRelease("duplicate licence") };lic[l.licenceId]=l }
        var seen:Set<String>=[],sets:Set<String>=[],aliases:Set<String>=[]
        for e in entries {
            guard seen.insert(e.id).inserted else { throw OpenTideConstantsError.invalidRelease("duplicate station id") }
            if e.status != "active" { continue }
            for cs in e.sets { guard let id=cs["set_id"].string,sets.insert(id).inserted,conv[cs["convention_id"].string ?? ""] != nil,lic[cs["licence_id"].string ?? ""] != nil else { throw OpenTideConstantsError.invalidRelease("set identity/reference invalid") } }
            for (sys,ids) in e.summary["aliases"].object { for alias in ids.array { guard let v=alias.string,aliases.insert(sys+"\u{0000}"+v).inserted else { throw OpenTideConstantsError.invalidRelease("duplicate alias") } } }
        }
        let active=Dictionary(uniqueKeysWithValues:entries.filter { $0.status=="active" }.map { ($0.id,$0) })
        for e in entries where e.status=="active" { if let ref=e.summary["reference_station_id"].string,active[ref]==nil { throw OpenTideConstantsError.invalidRelease("unresolved reference station") } }
        for entry in entries where entry.status == "active" {
            let models = try Reader.nativeOffsetModels(entry.summary, indexed: true)
            try Reader.predictionProfiles(entry.summary, models: models, indexed: true)
            for wrapper in entry.summary["subordinate_offset_alternatives"].array {
                let offsets = wrapper["offsets"]
                guard active[offsets["reference_station_id"].string ?? ""] != nil else { throw OpenTideConstantsError.invalidRelease("unresolved alternative reference station") }
                if let id = offsets["licence_id"].string, lic[id] == nil { throw OpenTideConstantsError.invalidRelease("offset licence unresolved") }
            }
        }
        func resolve(_ e:IndexEntry,_ visited:Set<String>,_ depth:Int)->Kind? {
            if let k=e.kind { return k }
            guard depth<16,e.summary["type"].string=="subordinate",let id=e.summary["reference_station_id"].string,!visited.contains(id),let ref=active[id] else { return nil }
            return resolve(ref,visited.union([e.id]),depth+1)
        }
        let resolvedEntries=entries.map { e in
            let kind:JSONValue=resolve(e,[],0).map { .string($0.rawValue) } ?? .null
            guard e.summary["kind"] != kind else { return e }
            var e=e,s=e.summary.object;s["kind"]=kind;e.summary = .object(s);return e
        }.sorted { $0.id<$1.id }
        return ValidatedLinks(conventions:conv,licences:lic,entries:resolvedEntries,byId:Dictionary(uniqueKeysWithValues:resolvedEntries.map { ($0.id,$0) }))
    }
    internal init(meta:JSONValue,entries:[IndexEntry],documents:[String:JSONValue],jsonl:URL?,indexPath:URL?,files:[FileInfo],commercialOnly:Bool,commercialBasis:String,historicalOffsetsPolicy:String,spanSource:(any NativeSpanSource)?=nil)throws {
        originToken=UUID()
        self.meta=meta;self.entries=entries;self.documents=documents;self.jsonl=jsonl;self.indexPath=indexPath;self.files=files;self.commercialOnly=commercialOnly;self.commercialBasis=commercialBasis;self.historicalOffsetsPolicy=historicalOffsetsPolicy
        let graph=try Self.validateLinks(meta:meta,entries:entries,commercialBasis:commercialBasis,historicalOffsetsPolicy:historicalOffsetsPolicy)
        convById=graph.conventions;licById=graph.licences;self.entries=graph.entries;byId=graph.byId
        self.spanSource=spanSource
        if let jsonl { reader=try FileHandle(forReadingFrom:jsonl) }
    }
    internal init(prepared fields:PreparedFields) {
        originToken=fields.originToken;meta=fields.meta;commercialOnly=fields.commercialOnly;commercialBasis=fields.commercialBasis
        historicalOffsetsPolicy=fields.historicalOffsetsPolicy;convById=fields.convById;licById=fields.licById
        entries=fields.entries;byId=fields.byId;documents=fields.documents;jsonl=fields.jsonl;indexPath=fields.indexPath
        files=fields.files;reader=fields.reader;spanSource=fields.spanSource;astroCache=fields.astroCache;closed=fields.closed;lru=fields.lru;lruOrder=fields.lruOrder
        zenodoVersionDoi=fields.zenodoVersionDoi
    }
    internal func checkOpen()throws { if closed { throw OpenTideConstantsError.io("the release is closed") } }
    public var conventions:[Convention] { get throws { try checkOpen();return meta["conventions"].array.map(Convention.init) } }
    public var licences:[Licence] { get throws { try checkOpen();return meta["licences"].array.compactMap { licById[$0["licence_id"].string ?? ""] } } }
    public func convention(conventionId:String)throws->Convention? { try checkOpen();return convById[conventionId] }
    public func licence(licenceId:String)throws->Licence? { try checkOpen();return licById[licenceId] }
    public var stationCount:Int { get throws { try checkOpen();return entries.filter { $0.status=="active" }.count } }
    public var tombstoneCount:Int { get throws { try checkOpen();return entries.filter { $0.status=="removed" }.count } }
    public var constituentNames:[String] { get throws { try checkOpen();return Set(entries.flatMap { $0.sets.flatMap { $0["constituents"].array.compactMap(\.string) } }).sorted() } }
    public var stats:Stats { get throws {
        try checkOpen();var type:[String:Int64]=[:],kind:[String:Int64]=[:],country:[String:Int64]=[:],source:[String:Int64]=[:],qc:[String:Int64]=[:]
        for e in entries where e.status=="active" {
            type[StationType(value:e.summary["type"]).rawValue,default:0]+=1
            if let k=e.kind { kind[k.rawValue,default:0]+=1 };if let c=e.summary["country"].string { country[c,default:0]+=1 }
            for cs in e.sets { let status=QcStatus(value:cs["qc_status"]);if [.ok,.flagged].contains(status),let s=cs["source"].string { source[s,default:0]+=1 };qc[status.rawValue,default:0]+=1 }
        }
        return Stats(type:type,kind:kind,country:country,source:source,qcStatus:qc)
    } }
    internal func commerciallyEligible(_ cs:JSONValue)->Bool {
        if !commercialOnly { return true }
        if commercialBasis == "strict" && cs["fallback"]["reason"].string == "licence_reading" { return false }
        return licById[cs["licence_id"].string ?? ""]?.commercialUse == true
    }
    internal func effective(_ e:IndexEntry, forMetadata: Bool = false)->String? {
        func eligible(_ cs: JSONValue) -> Bool {
            if forMetadata {
                return !commercialOnly || licById[cs["licence_id"].string ?? ""]?.commercialUse == true
            }
            return commerciallyEligible(cs)
        }
        guard let rid=e.summary["recommended_set_id"].string,let rec=e.sets.first(where: { $0["set_id"].string==rid }) else { return nil }
        if eligible(rec) { return rid }
        guard !rec["quantity"].isNull else { return nil }
        let q=Quantity(value:rec["quantity"])
        for status in ["ok","flagged"] { if let cs=e.sets.first(where: { $0["qc_status"].string==status && !$0["quantity"].isNull && Quantity(value:$0["quantity"])==q && eligible($0) }) { return cs["set_id"].string } }
        return nil
    }
    internal func predictionRecommendation(for station: Station) -> ConstantSet? {
        guard commercialOnly, commercialBasis == "strict" else { return station.recommendedSet }
        guard let entry = byId[station.stationId], let id = effective(entry) else { return nil }
        return station.constantSet(setId: id)
    }
    internal func rawStation(_ e:IndexEntry)throws->JSONValue {
        if let d=documents[e.id] { return d }
        do {
            let bytes:Data
            if let spanSource { bytes=try spanSource.read(e) }
            else {
                guard let reader,let offset=e.offset,let length=e.length else { throw OpenTideConstantsError.invalidRelease("no station data") }
                try reader.seek(toOffset:offset)
                guard let data=try reader.read(upToCount:length),data.count==length else { throw OpenTideConstantsError.invalidRelease("short indexed line") }
                bytes=data
            }
            let d=try JSONValue.parse(bytes)
            do { try Reader.validateSourceStation(d,conventions:convById,licences:licById) }
            catch OpenTideConstantsError.invalidRelease(let message,let fields) {
                throw OpenTideConstantsError.invalidRelease("index-v1.json: the line of \(e.id) is not a valid station: \(message)",fields)
            }
            try compare_station_source(e,d)
            return d
        } catch {
            if let indexPath { try? FileManager.default.removeItem(at:indexPath) }
            throw error
        }
    }
    internal func compare_station_source(_ e:IndexEntry,_ d:JSONValue)throws {
        var actual=IndexEntry.make(d,offset:e.offset,length:e.length).summary.object
        if actual["kind"]?.isNull==true,actual["type"]?.string=="subordinate",let ref=actual["reference_station_id"]?.string { actual["kind"]=byId[ref]?.summary["kind"] ?? .null }
        func require(_ ok:Bool)throws { if !ok { throw OpenTideConstantsError.invalidRelease("index-v1.json does not match release") } }
        let common=["station_id","status","name","name_folded","country","type","lat","lon","kind","aliases","reference_station_id","offsets_licence_id","recommended_set_id"]
        try require(common.allSatisfy { indexValueMatches(e.summary[$0],actual[$0]!) })
        let sourceSets=d["constant_sets"].array,projected=actual["sets"]!.array
        try require(e.sets.count==projected.count)
        for (index,set) in e.sets.enumerated() {
            let common=["set_id","source","source_type","quantity","qc_status","convention_id","licence_id","constituents"]
            try require(common.allSatisfy { indexValueMatches(set[$0],projected[index][$0]) })
            for key in ["fallback","current_bins"] {
                if set.object.keys.contains(key) { try require(indexValueMatches(set[key],projected[index][key])) }
                else if key=="fallback",e.presence?.fallback==true { try require(projected[index][key].isNull) }
            }
            if e.presence?.privateFields==true {
                for key in ["source_record_id","source_version","datum"] { try require(indexValueMatches(set[key],sourceSets[index][key])) }
            }
        }
        if e.summary.object.keys.contains("subordinate_offsets") { try require(indexValueMatches(e.summary["subordinate_offsets"],actual["subordinate_offsets"]!)) }
        else if e.presence?.subordinateOffsets==true { try require(actual["subordinate_offsets"]!.isNull) }
        for key in ["subordinate_offset_alternatives", "prediction_profiles"] where e.summary.object.keys.contains(key) {
            try require(indexValueMatches(e.summary[key], d[key]))
        }
        if e.summary.object.keys.contains("current_offsets") {
            let offsets=e.summary["current_offsets"].array,source=d["current_offsets"].array
            try require(offsets.count==source.count)
            let keys=["bin","reference_bin","reference_station_id","licence_id"]
            for (index,row) in offsets.enumerated() {
                if e.presence?.fullCurrentOffsets==true {
                    var full=source[index].object
                    for key in keys { full[key]=source[index][key] }
                    try require(indexValueMatches(row,.object(full)))
                } else { try require(keys.allSatisfy { indexValueMatches(row[$0],source[index][$0]) }) }
            }
        } else { try require(d["current_offsets"].array.isEmpty) }
    }
    private lazy var entryIndex:[String:Int]=Dictionary(entries.indices.map { (entries[$0].id,$0) },uniquingKeysWith: { first,_ in first })
    /// Whether an active entry's index summary omits policy fields that only its station record gives.
    private func needsPolicy(_ e:IndexEntry)->Bool {
        guard e.status=="active",e.presence != nil else { return false }
        let keys=e.summary.object.keys
        return !keys.contains("subordinate_offsets") || !keys.contains("current_offsets") || !keys.contains("subordinate_offset_alternatives") || !keys.contains("prediction_profiles") || e.sets.contains { !$0.object.keys.contains("fallback") || !$0.object.keys.contains("current_bins") }
    }
    private func hydrateEntry(at index:Int)throws {
        let e=entries[index]
        let row=try rawStation(e)
        _ = try Reader.station(row,conventions:convById,licences:licById,kind:e.kind,recommended:e.summary["recommended_set_id"].string)
        var full=IndexEntry.make(row,offset:e.offset,length:e.length)
        for wrapper in row["subordinate_offset_alternatives"].array {
            guard byId[wrapper["offsets"]["reference_station_id"].string ?? ""]?.status == "active" else { throw OpenTideConstantsError.invalidRelease("unresolved alternative reference station") }
        }
        var summary=full.summary.object;summary["kind"]=e.summary["kind"];full.summary = .object(summary)
        entries[index]=full;byId[e.id]=full
    }
    internal func hydratePolicy(stationId:String?=nil)throws {
        if let stationId {
            guard let index=entryIndex[stationId],needsPolicy(entries[index]) else { return }
            try hydrateEntry(at:index)
            return
        }
        let indices=entries.indices.filter { needsPolicy(entries[$0]) }
        spanSource?.prefetch(indices.map { entries[$0] })
        for index in indices { try hydrateEntry(at:index) }
    }
    /// The stations whose index summaries an entry's discovery policy reads: its reference station, its alternative
    /// references and the references of its current offsets.
    private func policyReferences(_ e:IndexEntry)->[String] {
        var ids:[String]=[]
        if let id=e.summary["reference_station_id"].string { ids.append(id) }
        for wrapper in e.summary["subordinate_offset_alternatives"].array { if let id=wrapper["offsets"]["reference_station_id"].string { ids.append(id) } }
        for row in e.summary["current_offsets"].array { if let id=row["reference_station_id"].string { ids.append(id) } }
        return ids
    }
    /// Fills the policy fields of these stations and of the stations their policy reads. The station records that
    /// this needs are read in one batch per round, not one request at a time.
    internal func hydratePolicy(stationIds ids:[String])throws {
        func hydrate(_ wanted:[String])throws {
            let indices=Set(wanted.compactMap { entryIndex[$0] }).filter { needsPolicy(entries[$0]) }.sorted()
            guard !indices.isEmpty else { return }
            spanSource?.prefetch(indices.map { entries[$0] })
            for index in indices where needsPolicy(entries[index]) { try hydrateEntry(at:index) }
        }
        func references()->[String] { ids.flatMap { byId[$0].map(policyReferences) ?? [] } }
        // The stations and the references their index summaries name, then the references only their records name.
        try hydrate(ids+references())
        try hydrate(references())
    }
    /// The entries in this order that pass keep, at most limit of them. The station records that keep reads are read
    /// a batch at a time, before keep is called for the batch.
    internal func selected(_ ordered:[IndexEntry],limit:Int64?,keep:(IndexEntry)throws->Bool)throws->[IndexEntry] {
        var out:[IndexEntry]=[],start=0
        while start<ordered.count {
            if let limit,out.count>=Int(limit) { break }
            let window=limit.map { max(1,min(Self.batchRecords,Int($0)-out.count)) } ?? Self.batchRecords
            let batch=ordered[start..<min(start+window,ordered.count)]
            try hydratePolicy(stationIds:batch.map(\.id))
            for e in batch {
                guard let current=byId[e.id] else { continue }
                if try keep(current) { out.append(current); if let limit,out.count>=Int(limit) { break } }
            }
            start+=batch.count
        }
        return out
    }
    internal static let batchRecords=64
    /// The active station with this id, or nil. A removed id whose tombstone names a `merged_into` station gives
    /// that station, with `redirectedFrom` set to the id asked for.
    public func station(stationId:String)throws->Station? {
        try lookup(stationId).station
    }
    /// The most tombstone `merged_into` links a station lookup follows; a longer chain is invalid_release.
    internal static let maxRedirectHops=8
    /// The station for an active id, or for a removed id whose `merged_into` links reach an active station; else the
    /// tombstone of the id asked for (links that end without a station), or neither (an unknown id). A loop, or more
    /// than `maxRedirectHops` links, is invalid_release. Internal links use `readStation`, which never redirects.
    internal func lookup(_ stationId:String)throws->(station:Station?,tombstone:Tombstone?) {
        if let s=try readStation(stationId) { return (s,nil) }
        guard let first=try tombstone(stationId:stationId) else { return (nil,nil) }
        var chain=[stationId]
        var current:Tombstone?=first
        while let t=current {
            let into=t.mergedInto
            if into.isEmpty { break }
            if chain.contains(into) { throw OpenTideConstantsError.invalidRelease("station \(stationId): merged_into links loop: \((chain+[into]).joined(separator:" -> "))") }
            if chain.count>Release.maxRedirectHops { throw OpenTideConstantsError.invalidRelease("station \(stationId): more than \(Release.maxRedirectHops) merged_into links") }
            chain.append(into)
            if let s=try readStation(into) { return (s.redirected(from:stationId),nil) }
            current=try tombstone(stationId:into)
        }
        return (nil,first)
    }
    internal func readStation(_ stationId:String)throws->Station? {
        try checkOpen();try hydratePolicy(stationId:stationId)
        try checkOpen();guard let e=byId[stationId],e.status=="active" else { return nil }
        if let s=lru[stationId] { lruOrder.removeAll { $0==stationId };lruOrder.append(stationId);return s }
        let s=try autoreleasepool { try Reader.station(rawStation(e),conventions:convById,licences:licById,kind:e.kind,recommended:effective(e, forMetadata: true)).withOrigin(originToken) }
        lru[stationId]=s;lruOrder.append(stationId);if lruOrder.count>256 { lru.removeValue(forKey:lruOrder.removeFirst()) };return s
    }
    public func requireStation(stationId:String)throws->Station {
        let found=try lookup(stationId)
        if let s=found.station { return s }
        if let t=found.tombstone { throw OpenTideConstantsError.stationRemoved("station removed",["tombstone":t.raw]) }
        throw OpenTideConstantsError.stationNotFound("no station \(stationId)")
    }
    public func tombstone(stationId:String)throws->Tombstone? { try checkOpen();guard let e=byId[stationId],e.status=="removed" else { return nil };return Tombstone(try rawStation(e)) }
    public func stationByAlias(system:String,aliasId:String)throws->Station? { try checkOpen();guard let e=entries.first(where: { $0.status=="active" && $0.summary["aliases"][system].array.contains(.string(aliasId)) }) else { return nil };return try readStation(e.id) }
    internal func eligible(_ cs:JSONValue,flagged:Bool,fallback:Bool,offsetLicence:String?=nil)->Bool {
        guard ["ok","flagged"].contains(cs["qc_status"].string ?? "") else { return false }
        if !cs["fallback"].isNull { if !fallback { return false } } else if cs["qc_status"].string != "ok" && !flagged { return false }
        if let id=offsetLicence,licById[id]==nil { return false }
        if !commercialOnly { return true }
        if commercialBasis=="strict" && cs["fallback"]["reason"].string=="licence_reading" { return false }
        return [cs["licence_id"].string, offsetLicence].compactMap { $0 }.allSatisfy { licById[$0]?.commercialUse == true }
    }
    internal func paths(_ e:IndexEntry,flagged:Bool,fallback:Bool,historical:Bool=true)->[JSONValue] {
        var out=e.sets.filter { eligible($0,flagged:flagged,fallback:fallback) };let off=e.summary["subordinate_offsets"]
        if off["offset_id"].string != nil {
            if historical && historicalEligible(e) { var x=off.object;x["quantity"] = .string("water_level");out.append(.object(x)) }
        } else if let ref=byId[e.summary["reference_station_id"].string ?? ""],let cs=ref.sets.first(where: { $0["source"].string=="noaa" && ["ok","flagged"].contains($0["qc_status"].string ?? "") && $0["quantity"].string=="water_level" }),eligible(cs,flagged:flagged,fallback:fallback,offsetLicence:e.summary["offsets_licence_id"].string) { out.append(cs) }
        for wrapper in e.summary["subordinate_offset_alternatives"].array {
            let offsets = wrapper["offsets"]
            var policy = offsets.object
            if !policy.keys.contains("qc_status") { policy["qc_status"] = .string("ok") }
            guard eligible(.object(policy), flagged: flagged, fallback: fallback),
                  let reference = byId[offsets["reference_station_id"].string ?? ""],
                  let selected = reference.sets.first(where: { $0["source"].string == "noaa" && ["ok", "flagged"].contains($0["qc_status"].string ?? "") && $0["quantity"].string == "water_level" }),
                  eligible(selected, flagged: flagged, fallback: fallback, offsetLicence: offsets["licence_id"].string) else { continue }
            var path = selected.object
            path["source"] = offsets["source"].string?.isEmpty == false ? offsets["source"] : selected["source"]
            path["source_type"] = offsets["source_type"].string?.isEmpty == false ? offsets["source_type"] : selected["source_type"]
            out.append(.object(path))
        }
        for co in e.summary["current_offsets"].array {
            guard let n=co["reference_bin"].integer,n>=1,n<=9007199254740991,let own=co["bin"].integer,own>=1,own<=9007199254740991,let ref=byId[co["reference_station_id"].string ?? ""],let cs=ref.sets.first(where: { ["ok","flagged"].contains($0["qc_status"].string ?? "") && $0["quantity"].string=="current" && $0["current_bins"].array.contains(where: { $0.integer==n }) }),eligible(cs,flagged:flagged,fallback:fallback,offsetLicence:co["licence_id"].string) else { continue };out.append(cs)
        }
        return out
    }
internal func betterHistoricalPath(_ e:IndexEntry)->Bool {
    if let rid=effective(e),e.sets.contains(where: { $0["set_id"].string==rid && ["ok","flagged"].contains($0["qc_status"].string ?? "") }) { return true }
    return !paths(e,flagged:false,fallback:false,historical:false).isEmpty
}
internal func historicalEligible(_ e:IndexEntry)->Bool {
        guard historicalOffsetsPolicy=="fallback",let ref=byId[e.summary["reference_station_id"].string ?? ""] else { return false }
        if let rid=effective(e),e.sets.contains(where: { $0["set_id"].string==rid && ["ok","flagged"].contains($0["qc_status"].string ?? "") }) { return false }
        if !paths(e,flagged:false,fallback:false,historical:false).isEmpty { return false }
        let own=e.summary["subordinate_offsets"]
        guard let cs=ref.sets.first(where: { $0["source"].string=="noaa" && $0["quantity"].string=="water_level" && ["ok","flagged"].contains($0["qc_status"].string ?? "") }),cs["qc_status"].string=="ok",cs["fallback"].isNull else { return false }
        if commercialOnly && (licById[own["licence_id"].string ?? ""]?.commercialUse != true || licById[cs["licence_id"].string ?? ""]?.commercialUse != true) { return false }
        guard let doc=try? rawStation(ref),let selectedId=cs["set_id"].string,let full=doc["constant_sets"].array.first(where: { $0["set_id"].string==selectedId }),let conv=convById[full["convention_id"].string ?? ""],let lic=licById[full["licence_id"].string ?? ""] else { return false }
        let constants=ConstantSet(raw:full,convention:conv,licence:lic,isRecommended:effective(ref)==selectedId,validation:doc["validation"].array.map(Validation.init).enumerated().filter { $0.element.setId==selectedId }.sorted { left,right in let a=left.element.window ?? "",b=right.element.window ?? "";return a==b ? left.offset < right.offset : a < b }.map(\.element))
        guard (try? Predict.historicalReferenceTable(self,constants:constants)) != nil else { return false }
        let datum=full["datum"]
        return full["set_id"].string?.hasPrefix(ref.id+"/")==true && full["source_record_id"]==own["provenance"]["reference_binding"]["noaa_id"] && datum["chart_datum"].string=="mllw" && datum["msl_offset_m"].number != nil && datum["named"]["mllw"].number==0 && datum["basis"]["mllw"]["kind"].string=="published"
    }
internal func filteredEntries(country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false,candidates:[IndexEntry]?=nil,limit:Int64?=nil)throws->[IndexEntry] {
    try checkOpen()
    // The index decides country, type and kind; the policy that may need station records runs only on the entries
    // that pass them (and the caller's bounds, distance or name), a batch at a time.
    let indexed=(candidates ?? entries).filter { e in
        e.status=="active" && (country==nil || e.summary["country"].string==country) && (type==nil || StationType(value:e.summary["type"]).rawValue==type) && (kind==nil || e.kind?.rawValue==kind)
    }
    return try selected(indexed,limit:limit) { e in
        paths(e,flagged:includeFlagged,fallback:includeFallback).contains { (source==nil || $0["source"].string==source) && (sourceType==nil || SourceType(value:$0["source_type"]).rawValue==sourceType) }
    }
}
public func stations(country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false)throws->[Station] {
    try filteredEntries(country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback).map { try requireStation(stationId:$0.id) }
}
public func iterStations(country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false)throws->(()throws->Station?) {
    let selected=try filteredEntries(country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback)
    var i=0
    return {
        try self.checkOpen()
        guard i<selected.count else { return nil }
        let station=try self.requireStation(stationId:selected[i].id)
        i+=1
        return station
    }
}
public func search(name:String,limit:Int64?=nil,match:String?=nil,country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false)throws->[Station] {
    let q=try Self.validatedSearchQuery(name:name,limit:limit,match:match)
    func rank(_ e:IndexEntry)->Int { let n=e.summary["name_folded"].string ?? "";if n==q{return 0};if match != nil{return 4};if n.hasPrefix(q){return 1};if n.contains(" "+q){return 2};return n.contains(q) ? 3:4 }
    let ranked=entries.filter { rank($0)<4 }.sorted { (rank($0),$0.summary["name_folded"].string ?? "",$0.id)<(rank($1),$1.summary["name_folded"].string ?? "",$1.id) }
    let selected=try filteredEntries(country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback,candidates:ranked,limit:limit)
    return try selected.map { try requireStation(stationId:$0.id) }
}
internal static func validatedSearchQuery(name:String,limit:Int64?,match:String?)throws->String {
    let q=NameFold.fold(name)
    guard !q.isEmpty,(limit==nil || limit!>0),(match==nil || match=="exact") else { throw OpenTideConstantsError.invalidArgument("invalid query/limit/match") }
    return q
}
public func bbox(south:Double,west:Double,north:Double,east:Double,limit:Int64?=nil,country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false)throws->[Station] {
    try Self.validateBboxArguments(south:south,west:west,north:north,east:east,limit:limit)
    let inside=entries.filter { entry in
        guard let lat=entry.summary["lat"].number,let lon=entry.summary["lon"].number else { return false }
        return south<=lat && lat<=north && (west<=east ? west<=lon && lon<=east : lon>=west || lon<=east)
    }
    let selected=try filteredEntries(country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback,candidates:inside,limit:limit)
    return try selected.map { try requireStation(stationId:$0.id) }
}
internal static func validateBboxArguments(south:Double,west:Double,north:Double,east:Double,limit:Int64?)throws {
    guard south.isFinite,west.isFinite,north.isFinite,east.isFinite,abs(south)<=90,abs(north)<=90,abs(west)<=180,abs(east)<=180,south<=north,(limit==nil || limit!>0) else { throw OpenTideConstantsError.invalidArgument("invalid bounds/limit") }
}
internal func distances(lat:Double,lon:Double,radiusKm:Double,country:String?,type:String?,kind:String?,source:String?,sourceType:String?,includeFlagged:Bool,includeFallback:Bool,limit:Int64?=nil)throws->[(Double,IndexEntry)] {
    try checkOpen()
    let within=entries.compactMap { e -> (Double,IndexEntry)? in
        guard let elat=e.summary["lat"].number,let elon=e.summary["lon"].number else { return nil }
        let p=lat*Double.pi/180,p2=elat*Double.pi/180,dl=(elon-lon)*Double.pi/180
        let a=pow(sin((p2-p)/2),2)+cos(p)*cos(p2)*pow(sin(dl/2),2)
        let distance=2*6371.0088*asin(min(1,sqrt(a)))
        return distance<=radiusKm ? (distance,e):nil
    }.sorted { ($0.0,$0.1.id)<($1.0,$1.1.id) }
    let distance=Dictionary(within.map { ($0.1.id,$0.0) },uniquingKeysWith: { first,_ in first })
    let selected=try filteredEntries(country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback,candidates:within.map(\.1),limit:limit)
    return selected.map { (distance[$0.id]!,$0) }
}
public func near(lat:Double,lon:Double,radiusKm:Double,limit:Int64?=nil,country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false)throws->[Nearby] {
    try Self.validateNearArguments(lat:lat,lon:lon,radiusKm:radiusKm,limit:limit)
    let selected=try distances(lat:lat,lon:lon,radiusKm:radiusKm,country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback,limit:limit)
    return try selected.map { Nearby(station:try requireStation(stationId:$0.1.id),distanceKm:$0.0) }
}
internal static func validateNearArguments(lat:Double,lon:Double,radiusKm:Double,limit:Int64?)throws {
    guard lat.isFinite,lon.isFinite,abs(lat)<=90,abs(lon)<=180,radiusKm>=0,!radiusKm.isNaN,(limit==nil || limit!>0) else { throw OpenTideConstantsError.invalidArgument("invalid geometry/limit") }
}
public func nearest(lat:Double,lon:Double,maxKm:Double?=nil,country:String?=nil,type:String?=nil,kind:String?=nil,source:String?=nil,sourceType:String?=nil,includeFlagged:Bool=false,includeFallback:Bool=false)throws->Nearby? {
    try near(lat:lat,lon:lon,radiusKm:maxKm ?? .infinity,limit:1,country:country,type:type,kind:kind,source:source,sourceType:sourceType,includeFlagged:includeFlagged,includeFallback:includeFallback).first
}
    internal func own(_ s:Station)throws { try checkOpen();guard s.hasOrigin(originToken),let actual=try readStation(s.stationId),actual.raw==s.raw else { throw OpenTideConstantsError.invalidArgument("foreign station") } }
    public func referenceStation(station:Station)throws->Station? { try checkOpen();try own(station);guard station.isSubordinate,let id=station.subordinateOffsets?.referenceStationId else { return nil };return try readStation(id) }
    public func subordinatesOf(station:Station)throws->[Station] { try checkOpen();try own(station);return try entries.filter { $0.status=="active" && $0.summary["type"].string=="subordinate" && $0.summary["reference_station_id"].string==station.stationId }.map { try requireStation(stationId:$0.id) } }
    private func tideSourceLicences(_ entry:IndexEntry)->[String] {
        if let setId=effective(entry),let selected=entry.sets.first(where: { $0["set_id"].string==setId }),let id=selected["licence_id"].string { return [id] }
        guard let reference=byId[entry.summary["reference_station_id"].string ?? ""],let selected=reference.sets.first(where: { $0["source"].string=="noaa" && $0["quantity"].string=="water_level" && ["ok","flagged"].contains($0["qc_status"].string ?? "") }),let id=selected["licence_id"].string else { return [] }
        var ids=[id]
        if let offsetsId=entry.summary["offsets_licence_id"].string { ids.append(offsetsId) }
        return ids.allSatisfy { licById[$0]?.commercialUse==true } ? ids : []
    }
    private func alternativeLicences(_ offsets: JSONValue) -> [String] {
        guard let reference = byId[offsets["reference_station_id"].string ?? ""],
              let selected = reference.sets.first(where: { $0["source"].string == "noaa" && $0["quantity"].string == "water_level" && ["ok", "flagged"].contains($0["qc_status"].string ?? "") }),
              let id = selected["licence_id"].string else { return [] }
        let ids = [id] + (offsets["licence_id"].string.map { [$0] } ?? [])
        return !commercialOnly || ids.allSatisfy { licById[$0]?.commercialUse == true } ? ids : []
    }
    public func attribution(stations:[Station]?=nil)throws->String {
        try checkOpen();var ids=Set<String>()
        for station in stations ?? [] {
            try own(station)
            try hydratePolicy(stationId: station.stationId)
            for wrapper in byId[station.stationId]!.summary["subordinate_offset_alternatives"].array { ids.formUnion(alternativeLicences(wrapper["offsets"])) }
        }
        if stations?.isEmpty != false { ids=Set(licById.values.filter { !commercialOnly || $0.commercialUse }.map(\.licenceId)) }
        else { for s in stations! { try own(s);if commercialOnly { ids.formUnion(tideSourceLicences(byId[s.stationId]!));continue };if let rec=s.recommendedSet { ids.insert(rec.licence.licenceId) };var entry=byId[s.stationId]!,seen=Set<String>();for _ in 0..<16 { guard seen.insert(entry.id).inserted else { break };if let id=entry.summary["offsets_licence_id"].string { ids.insert(id) };guard let ref=byId[entry.summary["reference_station_id"].string ?? ""] else { break };if let rid=effective(ref),let cs=ref.sets.first(where: { $0["set_id"].string==rid }),let id=cs["licence_id"].string { ids.insert(id);break };entry=ref } } }
        if commercialOnly { ids=Set(ids.filter { licById[$0]?.commercialUse==true }) }
        var seen=Set<String>(),parts:[String]=[]
        for id in ids.sorted() { let l=licById[id]!;if let p=l.raw["provider"].string { if seen.insert(p).inserted { parts.append("\(p): \(l.attribution)") } } else { parts.append(l.attribution) } }
        let ident=conceptDoi.map { "doi:\($0)" } ?? "https://data.opentideconstants.org/OTC_\(datestamp).json"
        var text="Tidal constants: OpenTideConstants \(datestamp), \(ident)."
        if !parts.isEmpty { text += " Sources: "+parts.joined(separator:"; ") }
        let nc=ids.sorted().compactMap { licById[$0] }.filter { !$0.commercialUse }
        if !nc.isEmpty { text += ". Non-commercial use only: "+nc.map { "\($0.raw["provider"].string ?? $0.licenceId) (\($0.spdx), \($0.termsUrl ?? ""))" }.joined(separator:"; ") }
        return text
    }
    internal func close() { closed=true;try? reader?.close();reader=nil;spanSource?.close();spanSource=nil;lru.removeAll();lruOrder.removeAll() }
    deinit { try? reader?.close();spanSource?.close() }
}

public extension Release {
    func heights(station: Station, start: Date, stop: Date, stepS: Int64 = 600, datum: String? = nil, setId: String? = nil, offsetId: String? = nil, units: String = "meters", profile: String? = nil) throws -> HeightSeries {
        try checkOpen()
        try validatePredictionUnits(units, height: true)
        let (a, b) = try Predict.window(start, stop, stepS: stepS)
        let context = try Predict.context(self, supplied: station, quantity: .waterLevel, setId: setId, datum: datum, series: true, offsetId: offsetId, profile: profile)
        var items: [HeightPoint] = []
        var time = a
        while time < b {
            items.append(HeightPoint(time: Date(timeIntervalSince1970: time), heightM: try context.total!.value(time)))
            time += Double(stepS)
        }
        return Predict.heightSeries(self, context: context, items: items, datum: datum).withUnits(units)
    }
    func heights(stationId: String, start: Date, stop: Date, stepS: Int64 = 600, datum: String? = nil, setId: String? = nil, offsetId: String? = nil, units: String = "meters", profile: String? = nil) throws -> HeightSeries {
        try checkOpen()
        try validatePredictionUnits(units, height: true)
        let (a, b) = try Predict.window(start, stop, stepS: stepS)
        let selectedStation = try requireStation(stationId: stationId)
        let context = try Predict.context(self, supplied: selectedStation, quantity: .waterLevel, setId: setId, datum: datum, series: true, offsetId: offsetId, profile: profile)
        var items: [HeightPoint] = []
        var time = a
        while time < b {
            items.append(HeightPoint(time: Date(timeIntervalSince1970: time), heightM: try context.total!.value(time)))
            time += Double(stepS)
        }
        return Predict.heightSeries(self, context: context, items: items, datum: datum).withUnits(units)
    }
    func heightsAt(station: Station, times: [Date], datum: String? = nil, setId: String? = nil, offsetId: String? = nil, units: String = "meters", profile: String? = nil) throws -> HeightSeries {
        try checkOpen()
        try validatePredictionUnits(units, height: true)
        let seconds = try times.map(predictionInstant)
        let context = try Predict.context(self, supplied: station, quantity: .waterLevel, setId: setId, datum: datum, series: true, offsetId: offsetId, profile: profile)
        let items = try seconds.map { HeightPoint(time: Date(timeIntervalSince1970: $0), heightM: try context.total!.value($0)) }
        return Predict.heightSeries(self, context: context, items: items, datum: datum).withUnits(units)
    }
    func heightsAt(stationId: String, times: [Date], datum: String? = nil, setId: String? = nil, offsetId: String? = nil, units: String = "meters", profile: String? = nil) throws -> HeightSeries {
        try checkOpen()
        try validatePredictionUnits(units, height: true)
        let seconds = try times.map(predictionInstant)
        let selectedStation = try requireStation(stationId: stationId)
        let context = try Predict.context(self, supplied: selectedStation, quantity: .waterLevel, setId: setId, datum: datum, series: true, offsetId: offsetId, profile: profile)
        let items = try seconds.map { HeightPoint(time: Date(timeIntervalSince1970: $0), heightM: try context.total!.value($0)) }
        return Predict.heightSeries(self, context: context, items: items, datum: datum).withUnits(units)
    }
    func extremes(station: Station, start: Date, stop: Date, datum: String? = nil, setId: String? = nil, offsetId: String? = nil, units: String = "meters", profile: String? = nil) throws -> ExtremeList {
        try checkOpen()
        try validatePredictionUnits(units, height: true)
        let (a, b) = try Predict.window(start, stop)
        let context = try Predict.context(self, supplied: station, quantity: .waterLevel, setId: setId, datum: datum, offsetId: offsetId, profile: profile, eventDefaults: true)
        return try Predict.extremes(self, context: context, start: a, stop: b, datum: datum).withUnits(units)
    }
    func extremes(stationId: String, start: Date, stop: Date, datum: String? = nil, setId: String? = nil, offsetId: String? = nil, units: String = "meters", profile: String? = nil) throws -> ExtremeList {
        try checkOpen()
        try validatePredictionUnits(units, height: true)
        let (a, b) = try Predict.window(start, stop)
        let selectedStation = try requireStation(stationId: stationId)
        let context = try Predict.context(self, supplied: selectedStation, quantity: .waterLevel, setId: setId, datum: datum, offsetId: offsetId, profile: profile, eventDefaults: true)
        return try Predict.extremes(self, context: context, start: a, stop: b, datum: datum).withUnits(units)
    }
    func currents(station: Station, start: Date, stop: Date, stepS: Int64 = 600, binNumber: Int64? = nil, setId: String? = nil, units: String = "m/s", profile: String? = nil) throws -> CurrentSeries {
        try checkOpen()
        try validatePredictionUnits(units, height: false)
        let (a, b) = try Predict.window(start, stop, stepS: stepS)
        let context = try Predict.context(self, supplied: station, quantity: .current, setId: setId, binNumber: binNumber, series: true, profile: profile)
        return try Predict.currents(self, context: context, start: a, stop: b, stepS: stepS).withUnits(units)
    }
    func currents(stationId: String, start: Date, stop: Date, stepS: Int64 = 600, binNumber: Int64? = nil, setId: String? = nil, units: String = "m/s", profile: String? = nil) throws -> CurrentSeries {
        try checkOpen()
        try validatePredictionUnits(units, height: false)
        let (a, b) = try Predict.window(start, stop, stepS: stepS)
        let selectedStation = try requireStation(stationId: stationId)
        let context = try Predict.context(self, supplied: selectedStation, quantity: .current, setId: setId, binNumber: binNumber, series: true, profile: profile)
        return try Predict.currents(self, context: context, start: a, stop: b, stepS: stepS).withUnits(units)
    }
    func currentEvents(station: Station, start: Date, stop: Date, binNumber: Int64? = nil, setId: String? = nil, units: String = "m/s", profile: String? = nil) throws -> CurrentEventList {
        try checkOpen()
        try validatePredictionUnits(units, height: false)
        let (a, b) = try Predict.window(start, stop)
        let context = try Predict.context(self, supplied: station, quantity: .current, setId: setId, binNumber: binNumber, profile: profile)
        return try Predict.currentEvents(self, context: context, start: a, stop: b).withUnits(units)
    }
    func currentEvents(stationId: String, start: Date, stop: Date, binNumber: Int64? = nil, setId: String? = nil, units: String = "m/s", profile: String? = nil) throws -> CurrentEventList {
        try checkOpen()
        try validatePredictionUnits(units, height: false)
        let (a, b) = try Predict.window(start, stop)
        let selectedStation = try requireStation(stationId: stationId)
        let context = try Predict.context(self, supplied: selectedStation, quantity: .current, setId: setId, binNumber: binNumber, profile: profile)
        return try Predict.currentEvents(self, context: context, start: a, stop: b).withUnits(units)
    }
    func datums(station: Station, setId: String? = nil, allSets: Bool = false) throws -> DatumsResult {
        try checkOpen()
        try own(station)
        let actual = try requireStation(stationId: station.stationId)
        if allSets {
            var infos = try actual.constantSets(includeNoConstants: true).map { Predict.datumInfo(setId: $0.setId, raw: try RetainedDatum.effective(self, station: actual, constants: $0)) }
            let offsets = actual.raw["subordinate_offsets"]
            if !offsets.isNull {
                let effective = try RetainedDatum.effective(self, station: actual, offsets: offsets)
                if effective["basis"].object.values.contains(where: { $0["_retained"].bool == true }) { infos.append(Predict.datumInfo(setId: nil, raw: effective)) }
            }
            return .all(infos)
        }
        if let constants = try Predict.chosen(self, station: actual, setId: setId) { return .one(Predict.datumInfo(setId: constants.setId, raw: try RetainedDatum.effective(self, station: actual, constants: constants))) }
        let offsets = actual.raw["subordinate_offsets"]
        return .one(offsets.isNull ? nil : Predict.datumInfo(setId: nil, raw: try RetainedDatum.effective(self, station: actual, offsets: offsets)))
    }
    func datums(stationId: String, setId: String? = nil, allSets: Bool = false) throws -> DatumsResult {
        try checkOpen()
        let selectedStation = try requireStation(stationId: stationId)
        try own(selectedStation)
        let actual = try requireStation(stationId: selectedStation.stationId)
        return try datums(station: actual, setId: setId, allSets: allSets)
    }
    func datumSources(station: Station, setId: String? = nil) throws -> DatumSources {
        try checkOpen()
        try own(station)
        let actual = try requireStation(stationId: station.stationId)
        let selected = try Predict.chosen(self, station: actual, setId: setId)
        return try Predict.datumSources(self, station: actual, selected: selected, setId: setId)
    }
    func datumSources(stationId: String, setId: String? = nil) throws -> DatumSources {
        try checkOpen()
        let station = try requireStation(stationId: stationId)
        return try datumSources(station: station, setId: setId)
    }
    func ranges(station: Station, setId: String? = nil) throws -> Ranges {
        try checkOpen()
        let result = try datums(station: station, setId: setId)
        guard case .one(let info) = result else { return Ranges(mn: nil, gt: nil, dhq: nil, dlq: nil) }
        return Predict.ranges(info)
    }
    func ranges(stationId: String, setId: String? = nil) throws -> Ranges {
        try checkOpen()
        let selectedStation = try requireStation(stationId: stationId)
        let result = try datums(station: selectedStation, setId: setId)
        guard case .one(let info) = result else { return Ranges(mn: nil, gt: nil, dhq: nil, dlq: nil) }
        return Predict.ranges(info)
    }
    func astroTable(id: String? = nil) throws -> AstroTable? {
        try checkOpen()
        let selected = id ?? meta["conventions"].array.compactMap { $0["astro_table_id"].string }.first
        guard let selected else { return nil }
        if let cached = astroCache[selected] { return cached }
        guard let raw = meta["astro_tables"].array.first(where: { $0["astro_table_id"].string == selected }) else { return nil }
        let table = try AstroTable(raw)
        astroCache[selected] = table
        return table
    }
}
