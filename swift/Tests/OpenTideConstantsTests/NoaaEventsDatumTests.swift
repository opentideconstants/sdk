import Foundation
import XCTest
@testable import OpenTideConstants

final class NoaaEventsDatumTests: XCTestCase {
    private let stationId = "OTC-P-0035"
    private let modelId = "OTC-P-0035/fes2022"
    private let offsetId = "OTC-P-0035/subordinate-offsets/OTC-P-0001"
    private let start = Date(timeIntervalSince1970: 1798761600)

    private func fixtureFile(mutating transform: ((inout [String: JSONValue]) -> Void)? = nil) throws -> URL {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = repository.appendingPathComponent("tests/noaa-events-datum.json")
        var document = try JSONValue.parse(Data(contentsOf: fixture)).object
        transform?(&document)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("OTC_20991231.7.json")
        do {
            try JSONValue.object(document).data().write(to: file)
            return file
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func withRelease(mutating transform: ((inout [String: JSONValue]) -> Void)? = nil,
                             body: (Release) throws -> Void) throws {
        let file = try fixtureFile(mutating: transform)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let release = try Reader.load(file, mode: .eager, commercialOnly: false,
                                      commercialBasis: "strict", historicalOffsetsPolicy: "fallback")
        defer { release.close() }
        try body(release)
    }

    func testDefaultEventsExposeOffsetIdentityAndPreserveExplicitChoices() async throws {
        let file = try fixtureFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let client = try await OpenTideConstants.open(file: file.path,
            cacheDir: file.deletingLastPathComponent().appendingPathComponent("cache").path, mode: .eager)
        defer { client.close() }
        let release = client.release
        let station = try XCTUnwrap(release.station(stationId: stationId))
        let stop = start.addingTimeInterval(86400)
        let defaults = try release.extremes(stationId: stationId, start: start, stop: stop)
        let explicit = try release.extremes(station: station, start: start, stop: stop, offsetId: offsetId)
        XCTAssertFalse(defaults.items.isEmpty)
        XCTAssertEqual(defaults.items, explicit.items)
        XCTAssertEqual(defaults.source, "noaa")
        XCTAssertEqual(defaults.method, .foldedOffsets)
        XCTAssertNil(defaults.setId)
        XCTAssertEqual(defaults.offsetId, offsetId)
        XCTAssertEqual(defaults.referenceSetId, "OTC-P-0001/noaa")
        XCTAssertEqual(defaults.referenceSourceVersion, explicit.referenceSourceVersion)
        XCTAssertEqual(defaults.sourceNote, explicit.sourceNote)
        XCTAssertEqual(defaults, try client.extremes(station: station, start: start, stop: stop))
        XCTAssertEqual(defaults, try client.extremes(stationId: stationId, start: start, stop: stop))

        let model = try client.extremes(stationId: stationId, start: start, stop: stop, setId: modelId)
        XCTAssertEqual(model.source, "fes2022")
        XCTAssertEqual(model.setId, modelId)
        XCTAssertNotEqual(defaults.items, model.items)
        for profile in ["official", "observed-best"] {
            let selected = try release.extremes(stationId: stationId, start: start, stop: stop, profile: profile)
            XCTAssertEqual(selected.source, "fes2022")
            XCTAssertEqual(selected.items, model.items)
        }
        let times = [start, start.addingTimeInterval(3600)]
        let continuous = try client.heightsAt(station: station, times: times)
        let selected = try release.heightsAt(stationId: stationId, times: times, setId: modelId)
        XCTAssertEqual(continuous.source, "fes2022")
        XCTAssertEqual(continuous.setId, modelId)
        XCTAssertEqual(continuous.items.map { $0.heightM.bitPattern }, selected.items.map { $0.heightM.bitPattern })
        XCTAssertEqual(try client.datumSources(station: station), try release.datumSources(stationId: stationId))
    }

    func testDiscoveryPreservesSourceValuesAndStoredRoutesWithoutBindingModelZero() throws {
        try withRelease { release in
            let station = try XCTUnwrap(release.station(stationId: stationId))
            let source = try XCTUnwrap(station.sourceRecords.first)
            let result = try release.datumSources(station: station)
            XCTAssertEqual(result.selectedSetId, modelId)
            XCTAssertNil(result.predictionBinding.chartDatum)
            XCTAssertEqual(result.predictionBinding.status, "unbound")
            XCTAssertEqual(result.predictionBinding.limitations, ["model_zero_not_bound_to_chart_datum"])
            let candidates = source.raw["retained_datums"].array
            XCTAssertEqual(candidates.count, 4)
            for (index, candidate) in candidates.enumerated() {
                let path = "$[\"source_records\"][0][\"retained_datums\"][\(index)]"
                let declaration = try XCTUnwrap(result.declarations.first { $0.fieldPath == path })
                XCTAssertEqual(declaration.scope, "station")
                XCTAssertNil(declaration.setId)
                XCTAssertEqual(declaration.candidate, candidate)
                XCTAssertEqual(declaration.provenance, source.provenance)
                XCTAssertEqual(declaration.sourceRecordId, source.sourceRecordId)
                XCTAssertEqual(declaration.disposition, "metadata_only")
            }
            let metre = try XCTUnwrap(result.declarations.first { $0.candidate["units"].string == "m" })
            XCTAssertEqual(metre.candidate["values"]["msl"].number, 1.12)
            XCTAssertEqual(metre.candidate["values"]["mllw"].number, 0)
            XCTAssertEqual(metre.candidate["frame"].string, "synthetic_station_datum")
            XCTAssertEqual(metre.candidate["restrictions"], candidates[0]["restrictions"])
            let hours = result.declarations.filter { $0.candidate["units"].string == "hours" }
            XCTAssertEqual(hours.count, 2)
            XCTAssertEqual(hours.first?.candidate["values"]["hwi"].number, 2)
            XCTAssertNotEqual(hours.first?.fieldPath, hours.last?.fieldPath)
            let unknown = try XCTUnwrap(result.declarations.first { $0.candidate["units"].string == "unknown" })
            XCTAssertEqual(unknown.candidate["values"]["datum"].number, 3)
            let label = try XCTUnwrap(result.declarations.first {
                $0.fieldPath == "$[\"source_records\"][0][\"original_metadata\"][\"DATUM INFORMATION\"]"
            })
            XCTAssertEqual(label.candidate, .string("Synthetic Station Datum"))
            let embedded = try XCTUnwrap(result.declarations.first {
                $0.fieldPath == "$[\"source_records\"][0][\"original_metadata\"][\"harmonic_models_json\"]::json[0][\"datum\"]"
            })
            let encoded = try XCTUnwrap(source.originalMetadata["harmonic_models_json"].string)
            let originalModel = try XCTUnwrap(JSONValue.parse(Data(encoded.utf8)).array.first)
            XCTAssertEqual(embedded.candidate, originalModel["datum"])
            XCTAssertEqual(embedded.scope, "station")

            let wrapper = try XCTUnwrap(station.raw["subordinate_offset_alternatives"].array.first)
            let storedId = try XCTUnwrap(wrapper["offset_id"].string)
            let stored = try XCTUnwrap(result.alternativePaths.first { $0.offsetId == storedId })
            XCTAssertEqual(result.alternativePaths.map(\.kind), ["set", "offset", "offset"])
            XCTAssertEqual(stored.datum, wrapper["offsets"]["datum"])
            XCTAssertEqual(stored.chartDatum, "mllw")
            let declaration = try XCTUnwrap(result.declarations.first {
                $0.fieldPath == "$[\"subordinate_offset_alternatives\"][0][\"offsets\"][\"datum\"]"
            })
            XCTAssertEqual(declaration.scope, "offset")
            XCTAssertEqual(declaration.provenance, wrapper["offsets"]["provenance"])
            XCTAssertEqual(declaration.candidate["named"]["mhhw"].number, 1.9)
            XCTAssertTrue(stored.qualifications.contains {
                $0["field_path"].string == "$[\"subordinate_offset_alternatives\"][0][\"offsets\"][\"qc_flags\"]"
                    && $0["value"] == wrapper["offsets"]["qc_flags"]
            })
            let filtered = try release.datumSources(stationId: stationId, setId: modelId)
            XCTAssertEqual(filtered.declarations.filter { $0.scope == "station" }, result.declarations.filter { $0.scope == "station" })
            XCTAssertFalse(filtered.declarations.contains { $0.scope == "offset" })
            XCTAssertEqual(filtered.alternativePaths, result.alternativePaths)
            XCTAssertEqual(filtered.predictionBinding, result.predictionBinding)
        }
    }

    func testOriginalSetOrderAndStoredProfileBindingsRemainAuthoritative() throws {
        try withRelease(mutating: { document in
            document["stations"] = .array(document["stations"]!.array.map { original in
                var station = original.object
                if original["station_id"].string == "OTC-P-0042" {
                    station["constant_sets"] = .array(Array(original["constant_sets"].array.reversed()))
                }
                if original["station_id"].string == self.stationId {
                    let binding: JSONValue = .object(["set_id": .string(self.modelId), "selection_status": .string("unmeasured")])
                    station["prediction_profiles"] = .object(["observed-best": binding, "official": binding])
                }
                return .object(station)
            })
        }) { release in
            let station = try XCTUnwrap(release.station(stationId: "OTC-P-0042"))
            let originals = station.raw["constant_sets"].array
            let result = try release.datumSources(station: station)
            XCTAssertEqual(result.alternativePaths.compactMap(\.setId), originals.compactMap { $0["set_id"].string })
            for (index, model) in originals.enumerated() where !model["datum"].isNull {
                let declaration = try XCTUnwrap(result.declarations.first {
                    $0.fieldPath == "$[\"constant_sets\"][\(index)][\"datum\"]"
                })
                XCTAssertEqual(declaration.setId, model["set_id"].string)
                XCTAssertEqual(declaration.candidate, model["datum"])
            }
            let selected = try release.datumSources(station: station, setId: "OTC-P-0042/noaa-b-flagged")
            XCTAssertEqual(selected.selectedSetId, "OTC-P-0042/noaa-b-flagged")
            XCTAssertEqual(selected.predictionBinding.status, "bound")
            XCTAssertTrue(selected.declarations.allSatisfy { $0.setId == selected.selectedSetId })
            XCTAssertEqual(selected.alternativePaths, result.alternativePaths)
            let events = try release.extremes(stationId: stationId, start: start, stop: start.addingTimeInterval(86400))
            XCTAssertEqual(events.source, "fes2022")
            XCTAssertNil(events.offsetId)
            XCTAssertThrowsError(try release.datumSources(station: station, setId: "missing")) { error in
                XCTAssertEqual((error as? OpenTideConstantsError)?.code, "invalid_argument")
            }
        }
    }
}
