import Foundation
import XCTest
@testable import OpenTideConstants

final class StrictCommercialPredictionTests: XCTestCase {
    func testLicenceReadingFallbackIsRejectedOnDirectAndReferencePredictionPaths() async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = repository.appendingPathComponent("tests/noaa-events-datum.json")
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        var stations = try XCTUnwrap(document["stations"] as? [[String: Any]])
        let referenceIndex = try XCTUnwrap(stations.firstIndex { $0["station_id"] as? String == "OTC-P-0001" })
        var sets = try XCTUnwrap(stations[referenceIndex]["constant_sets"] as? [[String: Any]])
        let setIndex = try XCTUnwrap(sets.firstIndex { $0["set_id"] as? String == "OTC-P-0001/noaa" })
        sets[setIndex]["fallback"] = ["reason": "licence_reading", "basis": "Synthetic control"]
        stations[referenceIndex]["constant_sets"] = sets
        let subordinateIndex = try XCTUnwrap(stations.firstIndex { $0["station_id"] as? String == "OTC-P-0035" })
        stations[subordinateIndex]["constant_sets"] = []
        stations[subordinateIndex]["recommended_set_id"] = NSNull()
        stations[subordinateIndex].removeValue(forKey: "recommended_is_fallback")
        document["stations"] = stations
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("OTC_20991231.7.json")
        try JSONSerialization.data(withJSONObject: document).write(to: file)
        let client = try await OpenTideConstants.open(file: file.path, cacheDir: directory.appendingPathComponent("cache").path,
                                                      mode: .eager, commercialOnly: true, commercialBasis: "strict")
        defer { client.close() }
        let start = Date(timeIntervalSince1970: 1798790400)
        let stop = start.addingTimeInterval(86400)
        let directHeights = try client.heightsAt(stationId: "OTC-P-0001", times: [start])
        let directExtremes = try client.extremes(stationId: "OTC-P-0001", start: start, stop: stop)
        XCTAssertNotEqual(directHeights.setId, "OTC-P-0001/noaa")
        XCTAssertNotEqual(directExtremes.setId, "OTC-P-0001/noaa")
        XCTAssertThrowsError(try client.heightsAt(stationId: "OTC-P-0035", times: [start]))
        XCTAssertThrowsError(try client.extremes(stationId: "OTC-P-0035", start: start, stop: stop))
        XCTAssertThrowsError(try client.heightsAt(stationId: "OTC-P-0001", times: [start], setId: "OTC-P-0001/noaa"))
        XCTAssertThrowsError(try client.extremes(stationId: "OTC-P-0001", start: start, stop: stop, setId: "OTC-P-0001/noaa"))
    }
}
