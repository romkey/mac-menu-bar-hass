import Foundation
import Observation
import SwiftUI

private struct ConfigFile: Codable {
    var instances: [HAInstance] = []
    var items: [MenuEntry] = []
    var refreshInterval: Double = 15

    init(instances: [HAInstance], items: [MenuEntry], refreshInterval: Double) {
        self.instances = instances
        self.items = items
        self.refreshInterval = refreshInterval
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instances = try c.decodeIfPresent([HAInstance].self, forKey: .instances) ?? []
        items = try c.decodeIfPresent([MenuEntry].self, forKey: .items) ?? []
        refreshInterval = try c.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? 15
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

    static let fileURL = directoryURL.appending(path: "config.json")

    init() {
        load()
    }

    func load() {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? Data(contentsOf: Self.fileURL) else { return }
        do {
            let file = try JSONDecoder().decode(ConfigFile.self, from: data)
            instances = file.instances
            items = file.items
            refreshInterval = file.refreshInterval
        } catch {
            loadError = error.localizedDescription
            // Keep a copy of the unreadable file so it isn't silently overwritten.
            let backup = Self.directoryURL.appending(path: "config.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: Self.fileURL, to: backup)
        }
    }

    func save() {
        guard !isLoading else { return }
        let file = ConfigFile(instances: instances, items: items, refreshInterval: refreshInterval)
        do {
            try FileManager.default.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(file)
            try data.write(to: Self.fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
        } catch {
            NSLog("HassMenu: failed to save config: \(error)")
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
