import XCTest
@testable import HassMenu

final class HistoryTests: XCTestCase {
    private let now: TimeInterval = 1_800_000_000

    /// Samples once a minute, ending now.
    private func samples(minutes: Int, _ value: (Double) -> Double?) -> [HistorySample] {
        (0...minutes).map { HistorySample(time: now - Double(minutes - $0) * 60, value: value(Double($0))) }
    }

    private func trend(_ s: [HistorySample], duration: Bool = false) -> Trend? {
        HistoryMath.trend(s, now: now, negativeIsGap: duration)
    }

    func testTrendDirections() {
        XCTAssertEqual(trend(samples(minutes: 60) { 20 + $0 * 0.01 }), .rising)
        XCTAssertEqual(trend(samples(minutes: 60) { 20 - $0 * 0.01 }), .falling)
        XCTAssertEqual(trend(samples(minutes: 60) { _ in 20 }), .steady)
        XCTAssertEqual(trend(samples(minutes: 60) { Int($0) % 2 == 0 ? 71 : 72 }), .steady)
        XCTAssertEqual(trend(samples(minutes: 1439) { $0 }), .rising, "steady growth all day is still rising")
        XCTAssertEqual(trend(samples(minutes: 120) { $0 < 60 ? $0 : 60 }), .steady, "levelled off")
    }

    func testTrendNeedsRecentData() {
        XCTAssertNil(trend([]))
        XCTAssertNil(trend(samples(minutes: 2) { $0 }))
        XCTAssertNil(trend(samples(minutes: 60) { $0 == 60 ? nil : $0 }))
        XCTAssertNil(HistoryMath.trend(samples(minutes: 60) { $0 }, now: now + 3600, negativeIsGap: false))
    }

    func testDurationTrendIgnoresNotRunning() {
        XCTAssertNil(trend(samples(minutes: 60) { _ in -1 }, duration: true))
        // Starting a cycle isn't a rise: only the running part counts.
        XCTAssertEqual(trend(samples(minutes: 30) { $0 < 15 ? -1 : 3600 - $0 * 60 }, duration: true), .falling)
    }

    func testAppendSkipsRepeatsBetweenHeartbeats() {
        var s: [HistorySample] = []
        HistoryMath.append(nil, at: 0, to: &s)
        XCTAssertTrue(s.isEmpty)
        for (t, v) in [(0, 1), (15, 1), (30, 2), (60, 2), (90, 2)] as [(Double, Double)] {
            HistoryMath.append(v, at: t, to: &s)
        }
        HistoryMath.append(nil, at: 100, to: &s)
        HistoryMath.append(nil, at: 500, to: &s)
        XCTAssertEqual(s.map(\.time), [0, 30, 90, 100])
    }

    func testPruneKeepsOneDay() {
        var s = samples(minutes: 2000) { $0 }
        HistoryMath.prune(&s, now: now)
        XCTAssertEqual(s.count, 1441)
        HistoryMath.prune(&s, now: now + 200_000)
        XCTAssertTrue(s.isEmpty)
    }

    func testSegmentsBreakAtGaps() {
        let s = [(0, 1), (60, 2), (5000, 3), (5060, nil), (5120, -4), (5180, 5)]
            .map { HistorySample(time: $0.0, value: $0.1) }
        XCTAssertEqual(HistoryMath.segments(s, since: 0, negativeIsGap: false).map { $0.map(\.value) }, [[1, 2], [3], [-4, 5]])
        XCTAssertEqual(HistoryMath.segments(s, since: 60, negativeIsGap: true).map { $0.map(\.value) }, [[2], [3], [5]])
    }

    private func list(_ pairs: [(Double, Double?)]) -> [HistorySample] {
        pairs.map { HistorySample(time: $0.0, value: $0.1) }
    }

    func testFillGapsOnlyAddsWhereNothingWasRecorded() {
        let own = list([(1000, 1), (1060, 1), (5000, 2)])
        let extra = list([(500, 9), (1030, 9), (2000, 9), (4000, nil), (5000, 9), (6000, 9)])
        XCTAssertEqual(HistoryMath.fillGaps(in: own, with: extra),
                       list([(500, 9), (1000, 1), (1060, 1), (2000, 9), (4000, nil), (5000, 2), (6000, 9)]))
        XCTAssertEqual(HistoryMath.fillGaps(in: [], with: extra), extra)
        XCTAssertEqual(HistoryMath.fillGaps(in: own, with: []), own)
    }

    func testExpandHoldsValuesUntilTheyChange() {
        let out = HistoryMath.expand(list([(0, 5), (3600, 6), (3602, 7), (4000, nil), (9000, 8)]), until: 10_000)
        let runs = HistoryMath.segments(out, since: 0, negativeIsGap: false)
        XCTAssertEqual(runs.count, 2, "only unavailability breaks the line")
        XCTAssertEqual(runs[0].last { $0.time < 3600 }?.time, 3599)
        XCTAssertEqual(runs[0].last?.value, 7)
        XCTAssertEqual(runs[1].last?.time, 9999)
        XCTAssertEqual(out.map(\.time), out.map(\.time).sorted())
    }

    func testParseHistory() throws {
        let json = """
        [[{"entity_id":"sensor.a","state":"1.5","attributes":{},"last_changed":"2026-12-23T10:00:00+00:00","last_updated":"2026-12-23T10:00:00+00:00"},
          {"state":"unavailable","last_changed":"2026-12-23T10:01:00.123456+00:00"},
          {"state":"2","last_changed":"2026-12-23T02:02:00.5-08:00"}], []]
        """
        let a = try XCTUnwrap(HAClient.parseHistory(Data(json.utf8))["sensor.a"])
        XCTAssertEqual(a.map(\.value), [1.5, nil, 2])
        XCTAssertEqual(a[1].time - a[0].time, 60.12, accuracy: 0.01)
        XCTAssertEqual(a[2].time - a[0].time, 120.5, accuracy: 0.01)
    }

    func testDownsampleKeepsExtremes() {
        let run = (0..<10_000).map { (time: Double($0), value: $0 == 5003 ? 99.0 : Double($0 % 7)) }
        let out = HistoryMath.downsample(run, bucket: 100)
        XCTAssertLessThanOrEqual(out.count, 202)
        XCTAssertEqual(out.map(\.value).max(), 99)
        XCTAssertEqual(out.first?.time, 0)
        XCTAssertEqual(out.last?.time, 9999)
    }

    @MainActor
    func testHistorySurvivesRestart() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/history.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(fileURL: url)
        try store.record(["a": state("21.5"), "b": state("idle")], at: Date().addingTimeInterval(-60))
        try store.record(["a": state("unavailable")])
        store.save()
        let loaded = HistoryStore(fileURL: url)
        XCTAssertEqual(loaded.series["a"]?.map(\.value), [21.5, nil])
        XCTAssertNil(loaded.series["b"])
    }

    func testDurationDisplay() throws {
        var entry = MenuEntry(kind: .entity, entityID: "sensor.dryer")
        XCTAssertEqual(StateFormatter.display(try state("3900", unit: "s"), for: entry), "3,900 s")
        entry.showAsDuration = true
        for (value, unit, expected) in [
            ("3900", "s", "01:05"), ("3900", nil, "01:05"), ("30", "s", "00:01"), ("0", "s", "00:00"),
            ("90", "min", "01:30"), ("1.5", "h", "01:30"), ("-1", "s", "Not running"),
            ("unavailable", "s", "Not running"), ("unknown", "s", "Not running"),
        ] as [(String, String?, String)] {
            XCTAssertEqual(StateFormatter.display(try state(value, unit: unit), for: entry), expected, value)
        }
    }

    private func state(_ value: String, unit: String? = nil) throws -> HAEntityState {
        var object: [String: Any] = ["entity_id": "sensor.dryer", "state": value]
        if let unit { object["attributes"] = ["unit_of_measurement": unit] }
        return try JSONDecoder().decode(HAEntityState.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
