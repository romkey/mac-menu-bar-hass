import Foundation
import Observation
import SwiftUI

private struct ConfigFile: Codable {
    var instances: [HAInstance] = []
    var items: [MenuEntry] = []
    var refreshInterval: Double = 15
    var sync = SyncState()

    init(instances: [HAInstance], items: [MenuEntry], refreshInterval: Double, sync: SyncState) {
        self.instances = instances
        self.items = items
        self.refreshInterval = refreshInterval
        self.sync = sync
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instances = try c.decodeIfPresent([HAInstance].self, forKey: .instances) ?? []
        items = try c.decodeIfPresent([MenuEntry].self, forKey: .items) ?? []
        refreshInterval = try c.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? 15
        sync = try c.decodeIfPresent(SyncState.self, forKey: .sync) ?? SyncState()
    }
}

/// Persists instances and menu items to ~/Library/Application Support/HassMenu/config.json
/// (file mode 0600, since it contains access tokens).
@MainActor
@Observable
final class ConfigStore {
    var instances: [HAInstance] = [] { didSet { save() } }
    var items: [MenuEntry] = [] { didSet { save() } }
    var refreshInterval: Double = 15 { didSet { save() } }
    var sync = SyncState() { didSet { save() } }

    /// Called after an edit on this Mac to anything that is shared with other Macs.
    @ObservationIgnored var onSharedEdit: (() -> Void)?
    @ObservationIgnored private var lastShared: SharedContent?

    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private(set) var loadError: String?

    nonisolated static let directoryURL: URL = {
        // Debug aid: HASSMENU_DATA_DIR keeps test runs away from the real configuration.
        if let dir = ProcessInfo.processInfo.environment["HASSMENU_DATA_DIR"], !dir.isEmpty {
            return URL(filePath: dir, directoryHint: .isDirectory)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "HassMenu", directoryHint: .isDirectory)
    }()

    nonisolated static let fileURL = directoryURL.appending(path: "config.json")

    @ObservationIgnored private let fileURL: URL
    private var backupFolder: URL { fileURL.deletingLastPathComponent().appending(path: "Backups", directoryHint: .isDirectory) }

    init(fileURL: URL = ConfigStore.fileURL) {
        self.fileURL = fileURL
        load()
    }

    func load() {
        isLoading = true
        defer { isLoading = false }
        defer { lastShared = sharedContent }
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let file = try JSONDecoder().decode(ConfigFile.self, from: data)
            instances = file.instances
            items = file.items
            refreshInterval = file.refreshInterval
            sync = file.sync
        } catch {
            loadError = error.localizedDescription
            // Keep a copy of the unreadable file so it isn't silently overwritten.
            let backup = fileURL.deletingLastPathComponent().appending(path: "config.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }
    }

    func save() {
        guard !isLoading else { return }
        let shared = sharedContent
        if shared != lastShared {
            lastShared = shared
            isLoading = true
            sync.modified = Date().timeIntervalSince1970
            isLoading = false
            onSharedEdit?()
        }
        do {
            try writePrivately(currentFile, to: fileURL)
        } catch {
            NSLog("HassMenu: failed to save config: \(error)")
        }
    }

    private var currentFile: ConfigFile {
        ConfigFile(instances: instances, items: items, refreshInterval: refreshInterval, sync: sync)
    }

    private func writePrivately(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SyncFile.encoder.encode(value).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Syncing

    /// This Mac's settings without anything private to it, such as access tokens.
    var sharedContent: SharedContent {
        SharedContent(instances: instances.map { SharedInstance(id: $0.id, name: $0.name, url: $0.url) }, items: items)
    }

    /// Replaces this Mac's settings with shared ones, keeping its own access tokens. Backs up the old settings first.
    func adopt(_ file: SharedSettingsFile) {
        if !sharedContent.isEmpty { backUp(currentFile) }
        let old = instances
        isLoading = true
        instances = file.content.instances.map { shared in
            // Macs that were set up separately have different IDs for the same server, so also match by URL.
            let match = old.first { $0.id == shared.id && !$0.token.isEmpty }
                ?? old.first { !$0.token.isEmpty && Self.normalized($0.url) == Self.normalized(shared.url) }
            return HAInstance(id: shared.id, name: shared.name, url: shared.url, token: match?.token ?? "")
        }
        items = file.content.items
        sync.base = file.content
        sync.modified = file.modified
        isLoading = false
        lastShared = sharedContent
        save()
    }

    private static func normalized(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Saves settings that are about to be replaced to the Backups folder, which keeps the latest 10.
    func backUp(_ value: some Encodable) {
        let stamp = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits).\(secondFraction: .fractional(3))",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        do {
            try writePrivately(value, to: backupFolder.appending(path: "settings \(stamp).json"))
            let all = try FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("settings ") && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for old in all.dropLast(10) { try FileManager.default.removeItem(at: old) }
        } catch {
            NSLog("HassMenu: failed to back up settings: \(error)")
        }
    }

    func instance(id: UUID?) -> HAInstance? {
        guard let id else { return nil }
        return instances.first { $0.id == id }
    }

    func instanceBinding(_ id: UUID) -> Binding<HAInstance>? {
        guard instances.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [unowned self] in self.instances.first { $0.id == id } ?? HAInstance(id: id) },
            set: { [unowned self] new in
                if let i = self.instances.firstIndex(where: { $0.id == id }) { self.instances[i] = new }
            }
        )
    }

    func itemBinding(_ id: UUID) -> Binding<MenuEntry>? {
        guard items.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [unowned self] in self.items.first { $0.id == id } ?? MenuEntry(kind: .divider) },
            set: { [unowned self] new in
                if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i] = new }
            }
        )
    }
}
