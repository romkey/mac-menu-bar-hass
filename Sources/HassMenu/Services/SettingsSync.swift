import Foundation
import Observation

/// The part of an instance that is shared between Macs. Deliberately has no access token.
struct SharedInstance: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var url: String
}

/// The settings that are shared between Macs.
struct SharedContent: Codable, Hashable, Sendable {
    var instances: [SharedInstance]
    var items: [MenuEntry]

    var isEmpty: Bool { instances.isEmpty && items.isEmpty }
}

/// The file kept in the sync folder.
struct SharedSettingsFile: Codable, Sendable {
    /// The newest version this app understands.
    static let currentVersion = 2

    var version: Int
    /// When the settings were last edited, in seconds since 1970.
    var modified: TimeInterval
    var content: SharedContent

    init(modified: TimeInterval, content: SharedContent) {
        // HassMenu 1.0 (version 1) would drop `notifyWhenFinished` when saving. Version 2 makes it ask to be
        // updated instead, but only once the option is in use, so until then it can keep syncing.
        version = content.items.contains(where: \.notifyWhenFinished) ? 2 : 1
        self.modified = modified
        self.content = content
    }
}

/// This Mac's sync settings, stored in its own config file.
struct SyncState: Codable, Hashable, Sendable {
    var folder: String?
    /// The content this Mac and the shared file last agreed on.
    var base: SharedContent?
    /// When this Mac's shared content was last edited.
    var modified: TimeInterval = 0
}

enum SyncError: LocalizedError {
    case folderMissing
    case newerVersion
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .folderMissing: return "The sync folder can’t be found"
        case .newerVersion: return "The shared settings were saved by a newer version of HassMenu. Update this Mac to sync."
        case .unreadable(let why): return "The shared settings can’t be read (\(why))"
        }
    }
}

enum SyncDecision: Equatable {
    case none
    /// Both sides already match; just remember that.
    case markSynced
    /// Save this Mac's settings to the shared file.
    case push(replacesNewEdits: Bool)
    /// Use the shared file's settings on this Mac.
    case adopt

    static func decide(local: SharedContent, localModified: TimeInterval,
                       base: SharedContent?, remote: SharedSettingsFile?) -> SyncDecision {
        guard let remote else {
            // Never create an empty file: the real one may still be on its way from another Mac.
            return local.isEmpty ? .none : .push(replacesNewEdits: false)
        }
        if remote.content == local { return base == local ? .none : .markSynced }
        if remote.content == base { return .push(replacesNewEdits: false) }
        if local == base { return .adopt }
        // Edited in both places: the latest edit wins.
        return localModified > remote.modified ? .push(replacesNewEdits: true) : .adopt
    }
}

/// Reads and writes the shared file. Runs off the main thread, since a cloud file may need downloading first.
enum SyncFile {
    static let name = "HassMenu Settings.json"
    private static let queue = DispatchQueue(label: "local.hassmenu.sync", qos: .utility)

    static func read(folder: URL) async throws -> SharedSettingsFile? {
        try await run {
            try checkFolder(folder)
            let url = folder.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { actual in
                result = Result { try Data(contentsOf: actual) }
            }
            if let coordinationError { throw coordinationError }
            return try decode(result.get())
        }
    }

    static func write(_ file: SharedSettingsFile, folder: URL) async throws {
        try await run {
            try checkFolder(folder)
            let data = try encoder.encode(file)
            var result: Result<Void, Error> = .failure(CocoaError(.fileWriteUnknown))
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: folder.appending(path: name), options: .forReplacing,
                                           error: &coordinationError) { actual in
                result = Result { try data.write(to: actual, options: .atomic) }
            }
            if let coordinationError { throw coordinationError }
            try result.get()
        }
    }

    static func decode(_ data: Data) throws -> SharedSettingsFile {
        struct Header: Decodable { var version: Int }
        do {
            guard try JSONDecoder().decode(Header.self, from: data).version <= SharedSettingsFile.currentVersion else {
                throw SyncError.newerVersion
            }
            return try JSONDecoder().decode(SharedSettingsFile.self, from: data)
        } catch let error as SyncError {
            throw error
        } catch {
            throw SyncError.unreadable(error.localizedDescription)
        }
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static func checkFolder(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SyncError.folderMissing
        }
    }

    private static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// Keeps menu items and instances in step with a shared file in iCloud Drive, Dropbox or any other synced folder.
@MainActor
@Observable
final class SettingsSync {
    private(set) var lastSynced: Date?
    private(set) var error: String?

    @ObservationIgnored private let config: ConfigStore
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pendingEdit: Task<Void, Never>?

    static let iCloudDrive = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
    static let iCloudFolder = iCloudDrive.appending(path: "HassMenu", directoryHint: .isDirectory)

    static var iCloudAvailable: Bool { FileManager.default.fileExists(atPath: iCloudDrive.path) }

    init(config: ConfigStore) {
        self.config = config
    }

    var folder: URL? { config.sync.folder.map { URL(filePath: $0, directoryHint: .isDirectory) } }

    func start() {
        config.onSharedEdit = { [weak self] in self?.editedLocally() }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.syncNow()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// Waits for typing to pause before saving to the shared file.
    private func editedLocally() {
        guard config.sync.folder != nil else { return }
        pendingEdit?.cancel()
        pendingEdit = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            // Not part of this task: a new edit must not interrupt a sync that has begun.
            Task { await self?.syncNow() }
        }
    }

    // MARK: Turning on and off

    /// Looks in a folder before syncing with it. Returns the settings already there if the user has to choose
    /// between them and this Mac's; otherwise turns syncing on.
    func turnOn(folder: URL) async throws -> SharedSettingsFile? {
        if folder.path == Self.iCloudFolder.path, Self.iCloudAvailable {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let remote = try await SyncFile.read(folder: folder)
        let local = config.sharedContent
        if let remote, remote.content != local, !local.isEmpty, !remote.content.isEmpty { return remote }
        let useShared = remote != nil && local.isEmpty
        await turnOn(folder: folder, remote: remote, useShared: useShared)
        return nil
    }

    func turnOn(folder: URL, remote: SharedSettingsFile?, useShared: Bool) async {
        // Treating one side as unedited makes the other side win.
        let base = useShared ? config.sharedContent : remote?.content
        if !useShared, let remote, !remote.content.isEmpty { config.backUp(remote) }
        config.sync = SyncState(folder: folder.path, base: base, modified: Date().timeIntervalSince1970)
        error = nil
        lastSynced = nil
        await syncNow()
    }

    func turnOff() {
        pendingEdit?.cancel()
        config.sync = SyncState()
        error = nil
        lastSynced = nil
    }

    // MARK: Syncing

    func syncNow() async {
        guard !isRunning, let folder else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            let remote = try await SyncFile.read(folder: folder)
            // Settings may have changed while the file was being read, so look at them only now.
            guard self.folder == folder else { return }
            let local = config.sharedContent
            switch SyncDecision.decide(local: local, localModified: config.sync.modified,
                                       base: config.sync.base, remote: remote) {
            case .none: break
            case .markSynced: config.sync.base = local
            case .adopt:
                if let remote { config.adopt(remote) }
            case .push(let replacesNewEdits):
                if replacesNewEdits, let remote { config.backUp(remote) }
                let modified = config.sync.modified > 0 ? config.sync.modified : Date().timeIntervalSince1970
                try await SyncFile.write(SharedSettingsFile(modified: modified, content: local), folder: folder)
                guard self.folder == folder else { return }
                config.sync.base = local
            }
            error = nil
            lastSynced = Date()
        } catch {
            guard self.folder == folder else { return }
            self.error = error.localizedDescription
        }
    }
}
