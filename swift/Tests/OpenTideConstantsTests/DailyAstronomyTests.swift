import XCTest
@testable import OpenTideConstants

final class DailyAstronomyTests: XCTestCase {
    private func total(first: Int64 = 1969, last: Int64 = 1970) throws -> HarmonicSum {
        let row: JSONValue = .object([
            "speed_deg_per_hour": .number(28.9841042),
            "f": .array(Array(repeating: .number(1), count: Int(last - first + 1))),
            "v0u_deg": .array(Array(repeating: .number(0), count: Int(last - first + 1)))
        ])
        let table = try AstroTable(.object([
            "first_year": .integer(first), "last_year": .integer(last),
            "constituents": .object(["M2": row])
        ]))
        return try HarmonicSum(table, [.object([
            "name": .string("M2"), "speed_deg_per_hour": .number(28.9841042),
            "amplitude_m": .number(1), "phase_deg": .number(0)
        ])], daily: true)
    }

    func testNegativeEpochAndYearBoundaryUsePerDayTerms() throws {
        let sum = try total()
        let previous = try sum.segmentData(-1)
        let same = try sum.segmentData(-86400)
        let next = try sum.segmentData(0)
        XCTAssertEqual(previous.1[0].amplitude, same.1[0].amplitude)
        XCTAssertEqual(previous.1[0].argument, same.1[0].argument)
        XCTAssertNotEqual(previous.0, next.0)
        XCTAssertEqual(try sum.value(-1), try sum.value(-1))
        XCTAssertNotEqual(previous.1[0].amplitude, next.1[0].amplitude)
    }

    func testLeapDayUsesItsOwnNoon() throws {
        let sum = try total(first: 2024, last: 2024)
        let leapDay = 1709164800.0
        let start = try sum.segmentData(leapDay)
        let end = try sum.segmentData(leapDay + 86399)
        let tomorrow = try sum.segmentData(leapDay + 86400)
        XCTAssertEqual(start.1[0].amplitude, end.1[0].amplitude)
        XCTAssertEqual(start.1[0].argument, end.1[0].argument)
        XCTAssertNotEqual(start.1[0].amplitude, tomorrow.1[0].amplitude)
    }

    func testDailyEventsAreInteriorStationaryRoots() throws {
        let sum = try total()
        let events = try unroundedHarmonicEvents(sum, start: -86400, stop: 86400)
        XCTAssertFalse(events.isEmpty)
        for event in events {
            XCTAssertNotEqual(event.time.truncatingRemainder(dividingBy: 86400), 0)
            XCTAssertLessThan(abs(try sum.value(event.time, derivative: true)), 0.00001)
            let before = try sum.value(event.time - 1, derivative: true)
            let after = try sum.value(event.time + 1, derivative: true)
            XCTAssertTrue(event.kind == "high" ? before > 0 && after < 0 : before < 0 && after > 0)
        }
    }
}
