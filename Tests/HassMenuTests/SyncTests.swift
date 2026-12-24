import XCTest
@testable import HassMenu

@MainActor
final class SyncTests: XCTestCase {
    private var root: URL!
    private var shared: URL { root.appending(path: "shared", directoryHint: .isDirectory) }
    private var sharedFile: URL { shared.appending(path: SyncFile.name) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: root)
    }

    private func mac(_ name: String) -> (ConfigStore, SettingsSync) {
        let config = ConfigStore(fileURL: root.appending(path: "\(name)/config.json"))
        return (config, SettingsSync(config: config))
    }

    private func item(_ id: String) -> MenuEntry { MenuEntry(kind: .entity, entityID: id) }
    private func backups(_ name: String) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "\(name)/Backups").path).count) ?? 0
    }

    func testDecisions() {
        func content(_ s: String) -> SharedContent { SharedContent(instances: [], items: [MenuEntry(kind: .group, displayName: s)].map { var e = $0; e.id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!; return e }) }
        let a = content("a"), b = content("b"), c = content("c"), empty = SharedContent(instances: [], items: [])
        func decide(_ local: SharedContent, _ base: SharedContent?, _ remote: SharedContent?, localNewer: Bool = true) -> SyncDecision {
            .decide(local: local, localModified: localNewer ? 2 : 0, base: base,
                    remote: remote.map { SharedSettingsFile(modified: 1, content: $0) })
        }
        XCTAssertEqual(decide(a, a, a), .none)
        XCTAssertEqual(decide(a, b, a), .markSynced)
        XCTAssertEqual(decide(b, a, a), .push(replacesNewEdits: false))
        XCTAssertEqual(decide(a, a, b), .adopt)
        XCTAssertEqual(decide(b, a, c), .push(replacesNewEdits: true))
        XCTAssertEqual(decide(b, a, c, localNewer: false), .adopt)
        XCTAssertEqual(decide(empty, a, a), .push(replacesNewEdits: false), "deleting everything is an edit")
        XCTAssertEqual(decide(empty, nil, nil), .none)
        XCTAssertEqual(decide(a, nil, nil), .push(replacesNewEdits: false))
    }

    func testVersionOneIsKeptUntilNotificationsAreUsed() throws {
        var entry = item("sensor.dryer")
        func version() throws -> Int {
            let file = SharedSettingsFile(modified: 1, content: SharedContent(instances: [], items: [entry]))
            return try SyncFile.decode(SyncFile.encoder.encode(file)).version
        }
        XCTAssertEqual(try version(), 1)
        entry.notifyWhenFinished = true
        XCTAssertEqual(try version(), 2, "HassMenu 1.0 must not overwrite the option")
    }

    func testTwoMacsStayInStepAndKeepTheirTokens() async throws {
        let (a, syncA) = mac("a"), (b, syncB) = mac("b")
        a.instances = [HAInstance(name: "Home", url: "http://ha:8123", token: "secret-a")]
        a.items = [item("sensor.one")]
        let asked = try await syncA.turnOn(folder: shared)
        XCTAssertNil(asked)
        XCTAssertFalse(try String(contentsOf: sharedFile, encoding: .utf8).contains("secret-a"))

        let askedB = try await syncB.turnOn(folder: shared)
        XCTAssertNil(askedB, "an empty Mac just takes the shared settings")
        XCTAssertEqual(b.items, a.items)
        XCTAssertEqual(b.instances.first?.token, "")

        b.instances[0].token = "secret-b"
        b.items.append(item("sensor.two"))
        await syncB.syncNow()
        await syncA.syncNow()
        XCTAssertEqual(a.items.map(\.entityID), ["sensor.one", "sensor.two"])
        XCTAssertEqual(a.instances[0].token, "secret-a")
        XCTAssertEqual(b.instances[0].token, "secret-b")
        XCTAssertFalse(try String(contentsOf: sharedFile, encoding: .utf8).contains("secret"))

        // Edits made while syncing wasn't running go out after a restart.
        a.items.removeFirst()
        let (_, restarted) = mac("a")
        await restarted.syncNow()
        await syncB.syncNow()
        XCTAssertEqual(b.items.map(\.entityID), ["sensor.two"])
    }

    func testLatestEditWinsAndTheOtherIsBackedUp() async throws {
        let (a, syncA) = mac("a"), (b, syncB) = mac("b")
        a.items = [item("sensor.start")]
        _ = try await syncA.turnOn(folder: shared)
        _ = try await syncB.turnOn(folder: shared)
        a.items = [item("sensor.from_a")]
        try await Task.sleep(for: .milliseconds(20))
        b.items = [item("sensor.from_b")]
        await syncB.syncNow()
        await syncA.syncNow()
        XCTAssertEqual(a.items.map(\.entityID), ["sensor.from_b"])
        XCTAssertEqual(backups("a"), 1)
    }

    func testChoosingBetweenExistingSettings() async throws {
        for useShared in [true, false] {
            try? FileManager.default.removeItem(at: sharedFile)
            let (a, syncA) = mac("a\(useShared)"), (b, syncB) = mac("b\(useShared)")
            a.instances = [HAInstance(url: "http://ha:8123")]
            a.items = [item("sensor.a")]
            b.instances = [HAInstance(url: "http://HA:8123/", token: "secret-b")]
            b.items = [item("sensor.b")]
            _ = try await syncA.turnOn(folder: shared)
            let remote = try await syncB.turnOn(folder: shared)
            XCTAssertNotNil(remote)
            XCTAssertNil(b.sync.folder, "nothing happens until the user chooses")
            await syncB.turnOn(folder: shared, remote: remote, useShared: useShared)
            await syncA.syncNow()
            XCTAssertEqual(a.items, b.items)
            XCTAssertEqual(b.items.map(\.entityID), [useShared ? "sensor.a" : "sensor.b"])
            XCTAssertEqual(b.instances[0].token, "secret-b", "the token follows the server's URL")
            XCTAssertEqual(backups("b\(useShared)"), 1)
        }
    }

    func testUnreadableFilesAndMissingFoldersChangeNothing() async throws {
        let (a, syncA) = mac("a")
        a.items = [item("sensor.a")]
        _ = try await syncA.turnOn(folder: shared)
        for bad in ["not json", #"{"version": 99, "layout": "unknown"}"#] {
            try Data(bad.utf8).write(to: sharedFile)
            a.items.append(item("sensor.more"))
            await syncA.syncNow()
            XCTAssertNotNil(syncA.error)
            XCTAssertEqual(try String(contentsOf: sharedFile, encoding: .utf8), bad)
        }
        XCTAssertEqual(a.items.count, 3)
        try FileManager.default.removeItem(at: shared)
        await syncA.syncNow()
        XCTAssertNotNil(syncA.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertEqual(a.items.count, 3)
    }

    func testKeepsTenBackups() {
        let (a, _) = mac("a")
        for i in 0..<12 {
            a.backUp(SharedContent(instances: [], items: [item("sensor.\(i)")]))
            usleep(2000)
        }
        XCTAssertEqual(backups("a"), 10)
    }
}
