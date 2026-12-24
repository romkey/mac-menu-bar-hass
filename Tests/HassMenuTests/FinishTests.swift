import XCTest
@testable import HassMenu

final class FinishTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    /// Feeds (minutes since start, remaining seconds) readings; returns the minutes at which it finished.
    private func finishes(_ readings: [(Double, Double?)]) -> [Double] {
        var tracker = FinishTracker()
        return readings.filter { tracker.update("a", remaining: $0.1, at: start.addingTimeInterval($0.0 * 60)) }.map(\.0)
    }

    func testFinishesOncePerCycle() {
        XCTAssertEqual(finishes([(0, 120), (1, 60), (2, 0), (3, 0), (4, -1), (9, 60), (10, -1), (11, -1)]), [2, 10])
    }

    func testIdleSensorNeverFinishes() {
        XCTAssertEqual(finishes([(0, 0), (1, -1), (2, nil), (3, 0)]), [])
    }

    func testMissingValueWaitsForExpectedEnd() {
        // A Home Assistant restart partway through.
        XCTAssertEqual(finishes([(0, 600), (1, nil), (2, nil), (3, 420), (10, 0)]), [10])
        // An appliance that goes unavailable when it's done.
        XCTAssertEqual(finishes([(0, 60), (0.5, nil), (1, nil), (2, nil)]), [1])
    }

    func testNoLongerWatchedIsForgotten() {
        var tracker = FinishTracker()
        XCTAssertFalse(tracker.update("a", remaining: 60, at: start))
        tracker.keep(only: [])
        XCTAssertFalse(tracker.update("a", remaining: 0, at: start))
    }

    @MainActor
    func testNotificationWaitsForPermissionAnswer() async throws {
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        let (delivered, deliver) = AsyncStream.makeStream(of: String.self)
        let notifier = FinishNotifier(
            requestPermission: {
                for await _ in answers { break }
                deliver.yield("answered")
            },
            deliver: { deliver.yield($0.content.title) })
        var entry = MenuEntry(kind: .entity, entityID: "sensor.dryer", displayName: "Dryer")
        entry.showAsDuration = true
        entry.notifyWhenFinished = true
        for value in ["60", "0"] {
            let json = Data(#"{"entity_id":"sensor.dryer","state":"\#(value)"}"#.utf8)
            let state = try JSONDecoder().decode(HAEntityState.self, from: json)
            notifier.update(entries: [entry], fetched: [EntityStore.key(nil, entry.entityID): state])
        }
        try await Task.sleep(for: .milliseconds(50))
        answer.yield()

        var events: [String] = []
        for await event in delivered {
            events.append(event)
            if events.count == 2 { break }
        }
        XCTAssertEqual(events, ["answered", "Dryer"])
    }

    func testOptionNeedsDurationAndSurvivesCoding() throws {
        var entry = MenuEntry(kind: .entity, entityID: "sensor.dryer")
        entry.notifyWhenFinished = true
        XCTAssertFalse(entry.notifiesWhenFinished)
        entry.showAsDuration = true
        XCTAssertTrue(entry.notifiesWhenFinished)
        let copy = try JSONDecoder().decode(MenuEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(copy, entry)
    }
}
