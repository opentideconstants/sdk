import CZlib
import Foundation
import XCTest
@testable import OpenTideConstants

/// Discovery reads policy records only for candidates, a batch at a time, and reads them ahead over HTTP Range
/// requests. These tests use a BGZF bundle of the shared fixture whose discovery index omits the policy fields
/// (fallback, current_bins) that only station records give, as the live index does.
final class DiscoveryPrefetchTests: XCTestCase {
    private static let stamp = "20991231.2"
    private static var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures/good/OTC_20991231.2.json")
    }

    // MARK: bundle

    private static func deflate(_ data: Data, windowBits: Int32) -> Data {
        var stream = z_stream()
        precondition(deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, windowBits, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: data.count + 1024)
        let status = data.withUnsafeBytes { input -> Int32 in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            return output.withUnsafeMutableBufferPointer { buffer in
                stream.next_out = buffer.baseAddress; stream.avail_out = uInt(buffer.count)
                return CZlib.deflate(&stream, Z_FINISH)
            }
        }
        precondition(status == Z_STREAM_END)
        return Data(output.prefix(output.count - Int(stream.avail_out)))
    }

    private static func member(_ value: Data) -> Data {
        let body = deflate(value, windowBits: -15)
        let size = 18 + body.count + 8
        var out = Data([31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 66, 67, 2, 0, UInt8((size - 1) & 255), UInt8((size - 1) >> 8)])
        out.append(body)
        let crc = value.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(value.count))) }
        for word in [crc, UInt32(value.count)] { for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8((word >> UInt32(shift)) & 255)) } }
        return out
    }

    struct Bundle {
        let stamp: String
        let directory: URL
        let archive: URL
        let archiveBytes: Data
        let rows: [String: String]
        let compressedOffset: [String: Int]
        let recordSha: [String: String]
    }

    /// The shared fixture with OTC-T-0001's NOAA set a licence-reading fallback.
    private static func bundle(at directory: URL) throws -> Bundle {
        try bundle(at: directory, fixture: fixture, stamp: stamp) { doc in try sharedFixtureChanges(doc) }
    }

    private static func sharedFixtureChanges(_ doc: JSONValue) throws -> JSONValue {
        var doc = doc
        // OTC-T-0001's NOAA set is a licence-reading fallback. Only its record says so (the index omits fallback), and
        // its subordinates OTC-T-0003/0004 reach their tide through it: discovery must read OTC-T-0001's record.
        var all = doc.object
        all["stations"] = .array(doc["stations"].array.map { station in
            guard station["station_id"].string == "OTC-T-0001" else { return station }
            var fields = station.object
            fields["constant_sets"] = .array(station["constant_sets"].array.map { set in
                guard set["set_id"].string == "OTC-T-0001/noaa" else { return set }
                var setFields = set.object
                setFields["fallback"] = .object(["reason": .string("licence_reading"), "basis": .string("test fixture")])
                return .object(setFields)
            })
            return .object(fields)
        })
        doc = .object(all)
        return doc
    }

    /// A BGZF bundle of fixture (after transform) whose discovery index omits fallback, current_bins,
    /// subordinate_offset_alternatives and prediction_profiles, as the live index does. wrongSha: stations whose
    /// directory row names another digest than their record's.
    private static func bundle(at directory: URL, fixture: URL, stamp: String, wrongSha: Set<String> = [],
                               transform: (JSONValue) throws -> JSONValue) throws -> Bundle {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let doc = try transform(try JSONValue.parse(Data(contentsOf: fixture)))
        let stations = doc["stations"].array.filter { ($0["status"].string ?? "active") == "active" }
        let records = try stations.map { try $0.data() }
        var entries: [JSONValue] = [], rows: [JSONValue] = [], members = Data()
        var logical = 0, offsets: [String: Int] = [:], shas: [String: String] = [:]
        for (station, record) in zip(stations, records) {
            let id = station["station_id"].string!
            var summary = IndexEntry.make(station, offset: UInt64(logical), length: record.count).summary.object
            summary["sets"] = .array(summary["sets"]!.array.map { set in
                var fields = set.object; fields.removeValue(forKey: "fallback"); fields.removeValue(forKey: "current_bins"); return .object(fields)
            })
            summary.removeValue(forKey: "subordinate_offset_alternatives"); summary.removeValue(forKey: "prediction_profiles")
            entries.append(.object(summary))
            let m = member(record + Data([10]))
            offsets[id] = members.count; shas[id] = SHA256.digest(record)
            rows.append(.object(["station_id": .string(id), "offset": .integer(Int64(logical)), "length": .integer(Int64(record.count)),
                                 "sha256": .string(wrongSha.contains(id) ? SHA256.digest(Data(id.utf8)) : shas[id]!), "bgzf_virtual_offset": .string(String(members.count * 65536)),
                                 "compressed_offset": .integer(Int64(members.count)), "compressed_length": .integer(Int64(m.count)),
                                 "block_count": .integer(1)]))
            members.append(m)
            logical += record.count + 1
        }
        // A subordinate's kind is its reference's when its own set does not give one, as the index states it.
        let kinds = Dictionary(entries.map { ($0["station_id"].string!, $0["kind"]) }, uniquingKeysWith: { a, _ in a })
        entries = entries.map { entry in
            guard entry["kind"].isNull, entry["type"].string == "subordinate", let reference = entry["reference_station_id"].string else { return entry }
            var fields = entry.object; fields["kind"] = kinds[reference] ?? .null; return .object(fields)
        }
        // The BGZF end-of-file member.
        members.append(Data([31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 66, 67, 2, 0, 27, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        let name = "OTC_\(stamp)"
        let archive = directory.appendingPathComponent("\(name).jsonl.gz")
        try members.write(to: archive)
        var gzi = Data()
        func u64(_ v: Int) { for shift in stride(from: 0, to: 64, by: 8) { gzi.append(UInt8((UInt64(v) >> UInt64(shift)) & 255)) } }
        u64(rows.count - 1)
        for row in rows.dropFirst() { u64(Int(row["compressed_offset"].integer!)); u64(Int(row["offset"].integer!)) }
        try gzi.write(to: directory.appendingPathComponent("\(name).jsonl.gz.gzi"))
        var meta = doc.object; meta.removeValue(forKey: "stations")
        try JSONValue.object(meta).data().write(to: directory.appendingPathComponent("\(name).meta.json"))
        let jsonl = records.reduce(Data()) { $0 + $1 + Data([10]) }
        let identity: [String: JSONValue] = ["index_version": .integer(1), "datestamp": .string(stamp), "jsonl": .string("\(name).jsonl"),
                                             "jsonl_sha256": .string(SHA256.digest(jsonl)), "jsonl_size": .integer(Int64(logical))]
        var index = identity; index["stations"] = .array(entries); index["by"] = .string("DiscoveryPrefetchTests")
        let indexBytes = try JSONValue.object(index).data()
        try deflate(indexBytes, windowBits: 31).write(to: directory.appendingPathComponent("\(name).index-v1.json.gz"))
        var station = identity
        station["stations"] = .array(rows)
        station["record_checksum_scope"] = .string("Exact indexed native JSON record bytes, excludes one trailing LF; whole logical SHA includes all LF bytes.")
        station["bgzf"] = .object(["filename": .string("\(name).jsonl.gz"), "bytes": .integer(Int64(members.count)), "sha256": .string(SHA256.digest(members)),
                                   "gzi_filename": .string("\(name).jsonl.gz.gzi"), "gzi_sha256": .string(SHA256.digest(gzi))])
        station["provenance"] = .object(["metadata_sha256": .string(try SHA256.file(directory.appendingPathComponent("\(name).meta.json"))),
                                         "existing_index_sha256": .string(SHA256.digest(indexBytes))])
        try deflate(try JSONValue.object(station).data(), windowBits: 31).write(to: directory.appendingPathComponent("\(name).station-index.json.gz"))
        var manifest: [String: String] = [:]
        for suffix in ["jsonl.gz", "jsonl.gz.gzi", "station-index.json.gz", "index-v1.json.gz", "meta.json"] {
            manifest["\(name).\(suffix)"] = try SHA256.file(directory.appendingPathComponent("\(name).\(suffix)"))
        }
        try manifest.keys.sorted().map { "\(manifest[$0]!)  \($0)\n" }.joined().write(to: directory.appendingPathComponent("\(name).sha256"), atomically: true, encoding: .utf8)
        return Bundle(stamp: stamp, directory: directory, archive: archive, archiveBytes: members, rows: manifest, compressedOffset: offsets, recordSha: shas)
    }

    private func scratch() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("otc-prefetch-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private static func io(_ root: URL, commercialOnly: Bool = false) -> ClientIO {
        ClientIO(cache: Cache(root: root), offline: false, mode: .stream, baseUrl: URL(string: "http://127.0.0.1/")!, timeout: 10, proxy: nil, caFile: nil,
                 userAgent: nil, onNetworkError: .raise, verifyOnOpen: false, commercialOnly: commercialOnly, commercialBasis: "strict",
                 historicalOffsetsPolicy: "fallback", logger: nil)
    }

    /// The bundle's archive read from disk (no network), as the old and new code both do for a local file.
    private static func local(_ bundle: Bundle, root: URL, commercialOnly: Bool = false) throws -> Release {
        try Reader.loadBGZF(bundle.directory, stamp: bundle.stamp, rows: bundle.rows, files: [], io: io(root, commercialOnly: commercialOnly),
                            archiveURL: nil, localArchive: bundle.archive)
    }

    /// The bundle's bootstrap in a cache, with the archive read over HTTP Range requests from url.
    private static func remote(_ bundle: Bundle, root: URL, url: URL) throws -> (Release, URL) {
        let directory = try Cache(root: root).releaseDir(bundle.stamp)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in bundle.rows.keys where !name.hasSuffix(".jsonl.gz") {
            try FileManager.default.copyItem(at: bundle.directory.appendingPathComponent(name), to: directory.appendingPathComponent(name))
        }
        try FileManager.default.copyItem(at: bundle.directory.appendingPathComponent("OTC_\(bundle.stamp).sha256"), to: directory.appendingPathComponent("OTC_\(bundle.stamp).sha256"))
        return (try Reader.loadBGZF(directory, stamp: bundle.stamp, rows: bundle.rows, files: [], io: io(root), archiveURL: url, localArchive: nil),
                directory.appendingPathComponent("station-records"))
    }

    // MARK: results equal the old hydrate-everything behaviour

    private typealias Query = (name: String, run: (Release) throws -> [String])

    private static var queryList: [Query] {
        var out: [Query] = []
        for limit in [nil, 1, 2, 5] as [Int64?] {
            let l = limit.map(String.init) ?? "nil"
            out.append(("near SF \(l)", { r in try r.near(lat: 37.8, lon: -122.4, radiusKm: 30, limit: limit).map { "\($0.station.stationId)@\($0.distanceKm)" } }))
            out.append(("near world \(l)", { r in try r.near(lat: 0, lon: 0, radiusKm: 20000, limit: limit).map { "\($0.station.stationId)@\($0.distanceKm)" } }))
            out.append(("bbox world \(l)", { r in try r.bbox(south: -90, west: -180, north: 90, east: 180, limit: limit).map(\.stationId) }))
            out.append(("search harbour \(l)", { r in try r.search(name: "harbour", limit: limit).map(\.stationId) }))
            out.append(("near SF noaa \(l)", { r in try r.near(lat: 37.8, lon: -122.4, radiusKm: 30, limit: limit, source: "noaa").map(\.station.stationId) }))
            out.append(("bbox official \(l)", { r in try r.bbox(south: -90, west: -180, north: 90, east: 180, limit: limit, sourceType: "official").map(\.stationId) }))
            out.append(("near SF flagged \(l)", { r in try r.near(lat: 37.8, lon: -122.4, radiusKm: 30, limit: limit, includeFlagged: true, includeFallback: true).map(\.station.stationId) }))
            out.append(("near SF subordinate \(l)", { r in try r.near(lat: 37.8, lon: -122.4, radiusKm: 30, limit: limit, type: "subordinate").map(\.station.stationId) }))
        }
        return out
    }

    private func queries(_ r: Release) throws -> [String: [String]] {
        var out: [String: [String]] = [:]
        for query in Self.queryList { out[query.name] = try query.run(r) }
        return out
    }

    func testQueriesEqualHydratingEveryStationFirst() throws {
        let root = scratch()
        let bundle = try Self.bundle(at: root.appendingPathComponent("bundle"))
        for commercialOnly in [false, true] {
            let eager = try Self.local(bundle, root: root.appendingPathComponent("eager-\(commercialOnly)"), commercialOnly: commercialOnly)
            try eager.hydratePolicy()  // the old behaviour: every station's policy before any filter
            var got: [String: [String]] = [:]
            // A new release per query, so that no earlier query has already read the records this one needs.
            for (index, query) in Self.queryList.enumerated() {
                let lazy = try Self.local(bundle, root: root.appendingPathComponent("lazy-\(commercialOnly)-\(index)"), commercialOnly: commercialOnly)
                got[query.name] = try query.run(lazy)
                lazy.close()
            }
            let want = try queries(eager)
            XCTAssertEqual(got, want, "commercialOnly=\(commercialOnly)")
            XCTAssertFalse(want["near world nil"]!.isEmpty)
            // OTC-T-0003's only tide path is its reference's fallback set: excluded by default, kept with includeFallback.
            XCTAssertEqual(got["near SF subordinate nil"], ["OTC-T-0004"], "commercialOnly=\(commercialOnly)")
            // Strict commercial use excludes a licence-reading fallback even when fallbacks are included.
            XCTAssertEqual(got["near SF flagged nil"]!.contains("OTC-T-0003"), !commercialOnly, "commercialOnly=\(commercialOnly)")
        }
    }

    /// OTC-P-0035's only discovery path is its alternative offsets to OTC-P-0042, which only its record names (the
    /// index omits subordinate_offset_alternatives): its own model set and its offsets reference OTC-P-0001's NOAA set
    /// are licence-reading fallbacks, and so is the NOAA set of OTC-P-0042 that the alternative reaches. Discovery
    /// must read OTC-P-0035's record, then OTC-P-0042's.
    private static func alternativeBundle(at directory: URL) throws -> Bundle {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fallback = JSONValue.object(["reason": .string("licence_reading"), "basis": .string("test fixture")])
        return try bundle(at: directory, fixture: repository.appendingPathComponent("tests/noaa-events-datum.json"), stamp: "20991231.7") { doc in
            var all = doc.object
            all["stations"] = .array(doc["stations"].array.map { station in
                var fields = station.object
                let id = station["station_id"].string
                fields["constant_sets"] = .array(station["constant_sets"].array.map { set in
                    guard ["OTC-P-0001/noaa", "OTC-P-0042/noaa-b-flagged", "OTC-P-0042/noaa-c-ok"].contains(set["set_id"].string ?? "") else { return set }
                    var setFields = set.object; setFields["fallback"] = fallback; return .object(setFields)
                })
                if id == "OTC-P-0035" {
                    fields["subordinate_offset_alternatives"] = .array(station["subordinate_offset_alternatives"].array.map { wrapper in
                        var w = wrapper.object, offsets = wrapper["offsets"].object
                        offsets["reference_station_id"] = .string("OTC-P-0042")
                        w["offsets"] = .object(offsets); return .object(w)
                    })
                }
                return .object(fields)
            })
            return .object(all)
        }
    }

    func testReferenceNamedOnlyByARecordIsRead() throws {
        let root = scratch()
        let bundle = try Self.alternativeBundle(at: root.appendingPathComponent("bundle"))
        let eager = try Self.local(bundle, root: root.appendingPathComponent("eager"))
        try eager.hydratePolicy()
        for (index, flagged) in [false, true].enumerated() {
            let lazy = try Self.local(bundle, root: root.appendingPathComponent("lazy-\(index)"))
            let got = try lazy.near(lat: 20.35, lon: -70, radiusKm: 1, includeFlagged: flagged).map(\.station.stationId)
            XCTAssertEqual(got, try eager.near(lat: 20.35, lon: -70, radiusKm: 1, includeFlagged: flagged).map(\.station.stationId), "flagged=\(flagged)")
            XCTAssertEqual(got, [], "OTC-P-0035's every path is a fallback (flagged=\(flagged))")
            lazy.close()
        }
        let lazy = try Self.local(bundle, root: root.appendingPathComponent("lazy-fallback"))
        XCTAssertEqual(try lazy.near(lat: 20.35, lon: -70, radiusKm: 1, includeFlagged: true, includeFallback: true).map(\.station.stationId), ["OTC-P-0035"])
    }

    // MARK: batches

    /// The real source, with a record of the entries each prefetch asks for.
    private final class RecordingSource: NativeSpanSource {
        let inner: any NativeSpanSource
        var batches: [[String]] = []
        init(_ inner: any NativeSpanSource) { self.inner = inner }
        func read(_ entry: IndexEntry) throws -> Data { try inner.read(entry) }
        func reopened() throws -> any NativeSpanSource { try inner.reopened() }
        func close() { inner.close() }
        func prefetch(_ entries: [IndexEntry]) { batches.append(entries.map(\.id)); inner.prefetch(entries) }
    }

    func testSelectedBatchesStayWithinTheLimit() throws {
        let root = scratch()
        let bundle = try Self.bundle(at: root.appendingPathComponent("bundle"))
        // Reference stations with no references: each batch's prefetch asks for exactly the batch's candidates.
        let candidates = ["OTC-T-0006", "OTC-T-0007", "OTC-T-0008", "OTC-T-0009", "OTC-T-0010", "OTC-T-0011", "OTC-T-0013",
                          "OTC-T-0014", "OTC-T-0015", "OTC-T-0016", "OTC-T-0017", "OTC-T-0018", "OTC-T-0020", "OTC-T-0022"]
        let eligible: Set<String> = ["OTC-T-0011", "OTC-T-0016", "OTC-T-0020", "OTC-T-0022"]
        for (index, limit) in ([nil, 1, 2, 3, 4, 64] as [Int64?]).enumerated() {
            let release = try Self.local(bundle, root: root.appendingPathComponent("r\(index)"))
            let recording = RecordingSource(release.spanSource!)
            release.spanSource = recording
            let ordered = candidates.map { release.byId[$0]! }
            var found = 0, windows: [Int] = []
            let got = try release.selected(ordered, limit: limit) { e in
                if windows.count < recording.batches.count { windows.append(limit.map { max(1, min(64, Int($0) - found)) } ?? 64) }
                let hit = eligible.contains(e.id); if hit { found += 1 }; return hit
            }
            let all = candidates.filter(eligible.contains)
            XCTAssertEqual(got.map(\.id), limit.map { Array(all.prefix(Int($0))) } ?? all, "limit=\(String(describing: limit))")
            XCTAssertEqual(recording.batches.flatMap { $0 }, Array(candidates.prefix(recording.batches.flatMap { $0 }.count)), "batches in order")
            XCTAssertEqual(recording.batches.count, windows.count, "one prefetch per batch")
            for (batch, window) in zip(recording.batches, windows) {
                XCTAssertLessThanOrEqual(batch.count, window, "limit=\(String(describing: limit)) batches=\(recording.batches.map(\.count))")
            }
            if let limit, Int(limit) <= all.count, let last = got.last {
                // No batch starts after the limit is met: the last batch ends at or before the last match's batch end.
                XCTAssertTrue(recording.batches.last!.contains(last.id), "limit=\(limit) batches=\(recording.batches)")
            }
            release.close()
        }
    }

    func testSelectedStopsWithinItsBatchWhenMostCandidatesFail() throws {
        let root = scratch()
        let bundle = try Self.bundle(at: root.appendingPathComponent("bundle"))
        let release = try Self.local(bundle, root: root)
        let entries = (0..<300).map { i in
            IndexEntry(summary: .object(["station_id": .string(String(format: "S%03d", i)), "status": .string("active")]), offset: nil, length: nil)
        }
        for entry in entries { release.byId[entry.id] = entry }
        let eligible = Set(entries.enumerated().filter { $0.offset % 7 == 0 }.map(\.element.id))
        for limit in [nil, 1, 9, 10, 42, 43, 63, 64, 65] as [Int64?] {
            var called: [String] = []
            let got = try release.selected(entries, limit: limit) { e in called.append(e.id); return eligible.contains(e.id) }
            let all = entries.map(\.id).filter(eligible.contains)
            let want = limit.map { Array(all.prefix(Int($0))) } ?? all
            XCTAssertEqual(got.map(\.id), want, "limit=\(String(describing: limit))")
            XCTAssertEqual(called, Array(entries.map(\.id).prefix(called.count)), "keep runs in order")
            if let limit, let last = want.last, want.count == Int(limit) {
                XCTAssertEqual(called.last, last, "keep stops at the limit=\(limit)")
            }
        }
    }

    // MARK: prefetch over HTTP

    private final class RangeServer {
        let process = Process(), input = Pipe(), output = Pipe()
        let url: URL
        /// Serves archive with Range; spans starting at `failing` get 404, spans starting at `corrupt` get one byte changed.
        init(archive: URL, failing: [Int], corrupt: [Int]) throws {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
            process.arguments = ["-e", #"""
require 'socket'
body = File.binread(ARGV[0])
failing = ARGV[1].split(',').map(&:to_i)
corrupt = ARGV[2].split(',').map(&:to_i)
server = TCPServer.new('127.0.0.1', 0)
puts "http://127.0.0.1:#{server.addr[1]}/archive"
STDOUT.flush
log = []
thread = Thread.new do
    loop do
        client = server.accept
        Thread.new(client) do |c|
            begin
                c.gets
                range = nil
                while (line = c.gets) && line != "\r\n"
                    range = line[/bytes=(\d+)-(\d+)/] ? [$1.to_i, $2.to_i] : range
                end
                a, b = range
                log << a
                if failing.include?(a)
                    c.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                else
                    slice = body.byteslice(a, b - a + 1)
                    slice.setbyte(slice.bytesize / 2, slice.getbyte(slice.bytesize / 2) ^ 1) if corrupt.include?(a)
                    c.write("HTTP/1.1 206 Partial Content\r\nContent-Length: #{slice.bytesize}\r\nContent-Range: bytes #{a}-#{b}/#{body.bytesize}\r\nConnection: close\r\n\r\n")
                    c.write(slice)
                end
            rescue IOError, SystemCallError
            ensure
                c.close
            end
        end
    end
end
STDIN.read
thread.kill
"""#, archive.path, failing.map(String.init).joined(separator: ","), corrupt.map(String.init).joined(separator: ",")]
            process.standardInput = input; process.standardOutput = output
            try process.run()
            let ready = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            url = try XCTUnwrap(URL(string: ready))
        }
        deinit { if process.isRunning { try? input.fileHandleForWriting.close(); process.waitUntilExit() } }
    }

    func testPrefetchCachesGoodRecordsAndReadRaisesForBadOnes() throws {
        let root = scratch()
        let bundle = try Self.bundle(at: root.appendingPathComponent("bundle"))
        let failing = "OTC-T-0003", corrupt = "OTC-T-0004"
        let server = try RangeServer(archive: bundle.archive, failing: [bundle.compressedOffset[failing]!], corrupt: [bundle.compressedOffset[corrupt]!])
        let (release, records) = try Self.remote(bundle, root: root.appendingPathComponent("cache"), url: server.url)
        let candidates = ["OTC-T-0001", "OTC-T-0002", failing, corrupt]
        release.spanSource?.prefetch(candidates.map { release.byId[$0]! })
        let cached = Set((try? FileManager.default.contentsOfDirectory(atPath: records.path)) ?? [])
        XCTAssertEqual(cached, Set(["OTC-T-0001", "OTC-T-0002"].map { bundle.recordSha[$0]! + ".json" }), "only the good records are cached")
        XCTAssertThrowsError(try release.station(stationId: failing)) { XCTAssertEqual(($0 as? OpenTideConstantsError)?.code, "network") }
        XCTAssertThrowsError(try release.station(stationId: corrupt)) { XCTAssertEqual(($0 as? OpenTideConstantsError)?.code, "checksum_mismatch") }
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: records.path)) ?? [])
        XCTAssertFalse(after.contains(bundle.recordSha[failing]! + ".json"))
        XCTAssertFalse(after.contains(bundle.recordSha[corrupt]! + ".json"))
        XCTAssertNotNil(try release.station(stationId: "OTC-T-0001"))
        release.close()
    }

    /// The member is valid BGZF (its gzip CRC holds) but the directory row names another SHA-256: only the record
    /// digest check can catch it.
    func testPrefetchRejectsAValidMemberWithAWrongRecordDigest() throws {
        let root = scratch()
        let wrong = "OTC-T-0002"
        let bundle = try Self.bundle(at: root.appendingPathComponent("bundle"), fixture: Self.fixture, stamp: Self.stamp,
                                     wrongSha: [wrong]) { doc in try Self.sharedFixtureChanges(doc) }
        let server = try RangeServer(archive: bundle.archive, failing: [], corrupt: [])
        let (release, records) = try Self.remote(bundle, root: root.appendingPathComponent("cache"), url: server.url)
        release.spanSource?.prefetch(["OTC-T-0001", wrong].map { release.byId[$0]! })
        let cached = Set((try? FileManager.default.contentsOfDirectory(atPath: records.path)) ?? [])
        XCTAssertEqual(cached, [bundle.recordSha["OTC-T-0001"]! + ".json"], "nothing is cached for the record with the wrong digest")
        XCTAssertThrowsError(try release.station(stationId: wrong)) { XCTAssertEqual(($0 as? OpenTideConstantsError)?.code, "checksum_mismatch") }
        XCTAssertEqual(Set((try? FileManager.default.contentsOfDirectory(atPath: records.path)) ?? []), cached)
        release.close()
    }

    func testRemoteNearReadsOnlyCandidateRecordsAndEqualsLocal() throws {
        let root = scratch()
        let bundle = try Self.bundle(at: root.appendingPathComponent("bundle"))
        let server = try RangeServer(archive: bundle.archive, failing: [], corrupt: [])
        let (release, records) = try Self.remote(bundle, root: root.appendingPathComponent("cache"), url: server.url)
        let local = try Self.local(bundle, root: root.appendingPathComponent("local"))
        let got = try release.near(lat: 37.8, lon: -122.4, radiusKm: 30).map(\.station.stationId)
        XCTAssertEqual(got, try local.near(lat: 37.8, lon: -122.4, radiusKm: 30).map(\.station.stationId))
        let cached = Set(try FileManager.default.contentsOfDirectory(atPath: records.path))
        XCTAssertEqual(cached, Set(["OTC-T-0001", "OTC-T-0002", "OTC-T-0003", "OTC-T-0004"].map { bundle.recordSha[$0]! + ".json" }))
        XCTAssertEqual(try queries(release), try queries(local))
        release.close()
    }

    // MARK: anchored matches, SHA-256, JSON integers

    func testAnchoredMatchesAreExact() {
        let hex = String(repeating: "a", count: 64)
        XCTAssertTrue(BGZF.matchesAnchored(hex, count: 64, body: { (48...57).contains($0) || (97...102).contains($0) }))
        for bad in [hex + "\n", hex + "\r\n", "\n" + hex, String(hex.dropLast()), hex + "a", hex.uppercased()] {
            XCTAssertFalse(BGZF.matchesAnchored(bad, count: 64, body: { (48...57).contains($0) || (97...102).contains($0) }), bad.debugDescription)
        }
        for good in ["0", "7", "123", "18446744073709551615"] { XCTAssertTrue(BGZF.matchesAnchored(good, count: nil), good) }
        for bad in ["", "0123", "00", "123\n", "123\r\n", "12a", "-1", " 1"] { XCTAssertFalse(BGZF.matchesAnchored(bad, count: nil), bad.debugDescription) }
    }

    func testSHA256KnownVectors() throws {
        XCTAssertEqual(SHA256.digest(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.digest(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let million = Data(repeating: 0x61, count: 1_000_000)
        XCTAssertEqual(SHA256.digest(million), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        let large = Data(repeating: 0x61, count: 1_500_000)
        XCTAssertEqual(SHA256.digest(large), "f30207a92765493dcdd80a5a2b541b3f67073c413676ab523b30c4feb12fac90")
        var streamed = SHA256()
        for size in [1, 63, 64, 65, 1000, 1_048_576, 450_431] { streamed.update(large.prefix(size)) }
        let joined = [1, 63, 64, 65, 1000, 1_048_576, 450_431].reduce(Data()) { $0 + large.prefix($1) }
        XCTAssertEqual(streamed.finalize(), SHA256.digest(joined))
        let file = scratch(); try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        try million.write(to: file.appendingPathComponent("a"))
        XCTAssertEqual(try SHA256.file(file.appendingPathComponent("a")), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testJSONIntegerBoundaries() throws {
        func parse(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }
        XCTAssertEqual(try parse("123456789012345678"), .integer(123456789012345678))
        XCTAssertEqual(try parse("-123456789012345678"), .integer(-123456789012345678))
        XCTAssertEqual(try parse("999999999999999999"), .integer(999999999999999999))
        XCTAssertEqual(try parse("1234567890123456789"), .integer(1234567890123456789))
        XCTAssertEqual(try parse("9223372036854775807"), .integer(Int64.max))
        XCTAssertEqual(try parse("-9223372036854775808"), .integer(Int64.min))
        XCTAssertEqual(try parse("9223372036854775808"), .number(9223372036854775808.0))
        XCTAssertEqual(try parse("-0"), .integer(0))
        XCTAssertEqual(try parse("0"), .integer(0))
        XCTAssertEqual(try parse("-0.0"), .number(-0.0))
        XCTAssertEqual(try parse("[1,-2,30]"), .array([.integer(1), .integer(-2), .integer(30)]))
        for bad in ["01", "-", "--1", "1.", "1e", "+1"] { XCTAssertThrowsError(try parse(bad), bad) }
        XCTAssertEqual(try parse(#"{"a":1,"a":2}"#), .object(["a": .integer(2)]))
        XCTAssertEqual(try parse(#""hé\n""#), .string("hé\n"))
        XCTAssertEqual(try parse(#""héllo""#), .string("héllo"))
    }
}
