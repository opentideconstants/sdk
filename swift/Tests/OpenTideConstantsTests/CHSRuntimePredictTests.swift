import Foundation
import XCTest
@testable import OpenTideConstants

final class CHSRuntimePredictTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1267401600)
    private let licenceNote = "Values must be fetched by the user from CHS IWLS under CHS terms. No CHS predictions or harmonic constants are bundled."
    private var metadata: [String: JSONValue] {
        ["quantity": .string("current"), "published_harmonics": .bool(false),
         "runtime_provider": .string("CHS IWLS"), "runtime_station_id": .string("07527"),
         "runtime_provider_station_id": .string("63aef09f84e5432cd3b6c509"),
         "runtime_status": .string("available"), "runtime_licence_note": .string(licenceNote)]
    }

    private func withRelease(_ metadata: [String: JSONValue]?, source: String = "chs-current-metadata", body: (Release) throws -> Void) throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = repository.appendingPathComponent("tests/fixtures/predict/OTC_20991231.7.json")
        var document = try JSONValue.parse(Data(contentsOf: fixture)).object
        if let metadata {
            document["stations"] = .array(document["stations"]!.array.map { value in
                var station = value.object
                station["source_records"] = .array([.object([
                    "source": .string(source), "source_version": .string("metadata-test"),
                    "source_record_id": .string("07527"), "role": .string("metadata"),
                    "disposition": .string("retained"), "detail": .string("Current metadata only"),
                    "licence_id": .null, "published_set_ids": .array([]),
                    "provenance": .object(["input_sha256": .array([]), "inventory_sha256": .string("test")]),
                    "original_metadata": .object(metadata)
                ])])
                return .object(station)
            })
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try JSONValue.object(document).data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let release = try Reader.load(file, mode: .eager, commercialOnly: false,
                                      commercialBasis: "strict", historicalOffsetsPolicy: "fallback")
        defer { release.close() }
        try body(release)
    }

    private func assertRuntime(_ release: Release, expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let stop = start.addingTimeInterval(86400)
        for stationId in ["OTC-P-0001", "OTC-P-0030"] {
            let operations: [() throws -> Void] = [
                { _ = try release.currents(stationId: stationId, start: self.start, stop: stop) },
                { _ = try release.currentEvents(stationId: stationId, start: self.start, stop: stop) }
            ]
            for operation in operations {
                XCTAssertThrowsError(try operation(), file: file, line: line) { error in
                    XCTAssertEqual((error as? OpenTideConstantsError)?.code, "no_constants", file: file, line: line)
                    XCTAssertEqual((error as? OpenTideConstantsError)?.message, expected, file: file, line: line)
                }
            }
        }
    }

    func testImplicitCurrentReportsExactProviderState() throws {
        let expected = "No bundled current constants; runtime_provider=CHS IWLS; runtime_station_id=07527; runtime_provider_station_id=63aef09f84e5432cd3b6c509; runtime_status=available. " + licenceNote
        try withRelease(metadata) { assertRuntime($0, expected: expected) }
        var unresolved = metadata
        unresolved.removeValue(forKey: "runtime_station_id")
        unresolved.removeValue(forKey: "runtime_provider_station_id")
        unresolved["historical_current_station_id"] = .string("4375")
        unresolved["runtime_status"] = .string("identity_unresolved")
        try withRelease(unresolved, source: "chs-tide-current-tables") {
            assertRuntime($0, expected: "No bundled current constants; runtime_provider=CHS IWLS; historical_current_station_id=4375; runtime_status=identity_unresolved. " + licenceNote)
        }
    }

    func testProviderPredicateRequiresExactSourceAndScalarFlags() throws {
        let wrongFields: [(String, JSONValue)] = [
            ("quantity", .string("water_level")), ("published_harmonics", .bool(true)),
            ("published_harmonics", .string("false")), ("runtime_provider", .string("other")),
            ("runtime_status", .string("unknown"))
        ]
        for (field, value) in wrongFields {
            var changed = metadata
            changed[field] = value
            try withRelease(changed) { release in
                XCTAssertThrowsError(try release.currents(stationId: "OTC-P-0001", start: start, stop: start)) { error in
                    XCTAssertEqual((error as? OpenTideConstantsError)?.code, "quantity_mismatch", field)
                }
            }
        }
        try withRelease(metadata, source: "other") { release in
            XCTAssertThrowsError(try release.currentEvents(stationId: "OTC-P-0001", start: start, stop: start)) { error in
                XCTAssertEqual((error as? OpenTideConstantsError)?.code, "quantity_mismatch")
            }
        }
    }

    func testExplicitSelectionAndValidationRemainAuthoritative() throws {
        try withRelease(metadata) { release in
            for (setId, expected) in [("OTC-P-0001/noaa", "quantity_mismatch"), ("missing", "invalid_argument")] {
                XCTAssertThrowsError(try release.currents(stationId: "OTC-P-0001", start: start, stop: start, setId: setId)) { error in
                    XCTAssertEqual((error as? OpenTideConstantsError)?.code, expected)
                }
            }
            XCTAssertThrowsError(try release.currents(stationId: "OTC-P-0001", start: start, stop: start, binNumber: 0)) { error in
                XCTAssertEqual((error as? OpenTideConstantsError)?.code, "invalid_argument")
            }
            let station = try release.requireStation(stationId: "OTC-P-0001")
            XCTAssertThrowsError(try Predict.context(release, supplied: station, quantity: .current, setId: nil, offsetId: "missing")) { error in
                XCTAssertEqual((error as? OpenTideConstantsError)?.code, "invalid_argument")
            }
        }
    }

    func testWaterLevelCurrentModelAndCurrentOffsetsRemainUnchanged() throws {
        try withRelease(nil) { baseline in
            try withRelease(metadata) { release in
                let stop = start.addingTimeInterval(86400)
                XCTAssertEqual(try release.heights(stationId: "OTC-P-0001", start: start, stop: stop),
                               try baseline.heights(stationId: "OTC-P-0001", start: start, stop: stop))
                XCTAssertEqual(try release.currents(stationId: "OTC-P-0016", start: start, stop: stop),
                               try baseline.currents(stationId: "OTC-P-0016", start: start, stop: stop))
                for id in ["OTC-P-0016", "OTC-P-0050"] {
                    XCTAssertEqual(try release.currentEvents(stationId: id, start: start, stop: stop),
                                   try baseline.currentEvents(stationId: id, start: start, stop: stop))
                }
            }
        }
    }
}
