import Foundation
import XCTest
@testable import OpenTideConstants

/// Station lookups follow tombstone `merged_into` links (tests/fixtures/redirect). No servers: local files only.
final class RedirectTests: XCTestCase {
    private func fixture(_ name: String) -> String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures/redirect/\(name)").path
    }
    private let at = [Date(timeIntervalSince1970: 4_083_955_200)]   // 2099-06-01T00:00:00Z

    private func eachClient(_ body: (OpenTideConstants) throws -> Void) async throws {
        for (name, mode) in [("OTC_20991231.2.json", Mode.eager), ("OTC_20991231.2.jsonl", Mode.stream)] {
            let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: cache) }
            let client = try await OpenTideConstants.open(file: fixture(name), cacheDir: cache.path, mode: mode)
            defer { client.close() }
            try body(client)
        }
    }

    private func assertRedirected(_ c: OpenTideConstants, _ asked: String, _ survivor: String, line: UInt = #line) throws {
        for station in [try XCTUnwrap(try c.station(stationId: asked)), try c.requireStation(stationId: asked)] {
            XCTAssertEqual(station.stationId, survivor, line: line)
            XCTAssertEqual(station.redirectedFrom, asked, line: line)
        }
    }

    private func code(_ body: () throws -> Any?) -> String? {
        do { _ = try body(); return nil } catch { return (error as? OpenTideConstantsError)?.code }
    }

    func testDirectLookupIsNotRedirected() async throws {
        try await eachClient { c in
            XCTAssertNil(try c.station(stationId: "OTC-T-0001")?.redirectedFrom)
            XCTAssertNil(try c.requireStation(stationId: "OTC-T-0001").redirectedFrom)
        }
    }

    func testOneHop() async throws {
        try await eachClient { c in
            try assertRedirected(c, "OTC-T-0005", "OTC-T-0001")
            XCTAssertEqual(try c.station(stationId: "OTC-T-0005"), try c.station(stationId: "OTC-T-0001"))   // == ignores redirectedFrom
            XCTAssertEqual(try c.tombstone(stationId: "OTC-T-0005")?.mergedInto, "OTC-T-0001")
        }
    }

    func testMultiHop() async throws {
        try await eachClient { c in
            try assertRedirected(c, "OTC-T-0901", "OTC-T-0001")   // 0901 -> 0902 -> 0005 -> 0001
            try assertRedirected(c, "OTC-T-0931", "OTC-T-0001")   // 8 links, the most a lookup follows
        }
    }

    func testLoopAndTooManyLinksAreInvalidRelease() async throws {
        try await eachClient { c in
            for lookup in [{ (id: String) throws -> Any? in try c.station(stationId: id) }, { (id: String) throws -> Any? in try c.requireStation(stationId: id) }] {
                XCTAssertEqual(code { try lookup("OTC-T-0911") }, "invalid_release")
                XCTAssertEqual(code { try lookup("OTC-T-0930") }, "invalid_release")   // 9 links
            }
            do { _ = try c.station(stationId: "OTC-T-0911"); XCTFail("no error") } catch let error as OpenTideConstantsError {
                XCTAssertTrue(error.message.contains("OTC-T-0911 -> OTC-T-0912 -> OTC-T-0911"), error.message)
            }
            do { _ = try c.station(stationId: "OTC-T-0930"); XCTFail("no error") } catch let error as OpenTideConstantsError {
                XCTAssertTrue(error.message.contains("more than 8 merged_into links"), error.message)
            }
        }
    }

    func testRemovalWithoutMergedInto() async throws {
        try await eachClient { c in
            // OTC-T-0921 has no merged_into; 0922 links to it; 0923 links to an id the release does not have
            for id in ["OTC-T-0921", "OTC-T-0922", "OTC-T-0923"] {
                XCTAssertNil(try c.station(stationId: id))
                do { _ = try c.requireStation(stationId: id); XCTFail("no error") } catch let error as OpenTideConstantsError {
                    XCTAssertEqual(error.code, "station_removed")
                    XCTAssertEqual(error.fields["tombstone"]?["station_id"].string, id)
                }
            }
            XCTAssertEqual(try c.tombstone(stationId: "OTC-T-0921")?.mergedInto, "")
            XCTAssertEqual(code { try c.requireStation(stationId: "OTC-T-9999") }, "station_not_found")
        }
    }

    func testPredictionsAndAttributionUseTheSurvivor() async throws {
        try await eachClient { c in
            let via = try c.heightsAt(stationId: "OTC-T-0901", times: at)
            let direct = try c.heightsAt(stationId: "OTC-T-0001", times: at)
            XCTAssertEqual(via.stationId, "OTC-T-0001")
            XCTAssertEqual(via.items.map(\.heightM), direct.items.map(\.heightM))
            XCTAssertEqual(code { try c.heightsAt(stationId: "OTC-T-0921", times: at) }, "station_removed")
            let station = try XCTUnwrap(try c.station(stationId: "OTC-T-0005"))
            XCTAssertEqual(try c.attribution(stations: [station]), try c.attribution(stations: [try XCTUnwrap(try c.station(stationId: "OTC-T-0001"))]))
            XCTAssertEqual(try c.heightsAt(station: station, times: at).items.map(\.heightM), direct.items.map(\.heightM))
        }
    }
}
