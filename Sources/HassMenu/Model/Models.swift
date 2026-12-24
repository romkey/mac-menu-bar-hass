import Foundation

/// A Home Assistant server the app talks to.
struct HAInstance: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var url = ""
    var token = ""

    init(id: UUID = UUID(), name: String = "", url: String = "", token: String = "") {
        self.id = id
        self.name = name
        self.url = url
        self.token = token
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
    }

    var displayName: String {
        if !name.isEmpty { return name }
        if let host = URL(string: url)?.host(), !host.isEmpty { return host }
        return "Untitled"
    }
}

enum EntryKind: String, Codable, Sendable {
    case entity
    case group
    case divider
}

/// One row in the menu. The menu is a flat, ordered list of these:
/// a `group` header gathers the entities below it, up to the next divider or group header.
struct MenuEntry: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var kind: EntryKind

    // Entity fields
    var instanceID: UUID?
    var entityID = ""
    var readOnly = false
    /// Show a numeric sensor as hh:mm; negative or missing values mean "not running".
    var showAsDuration = false
    /// Show a notification when the duration runs out. Applies only with `showAsDuration`.
    var notifyWhenFinished = false

    // Shared: display name override for entities, title for groups
    var displayName = ""
    /// SF Symbol name override (entities and groups).
    var icon = ""

    // Group fields
    var collapsible = true
    var startCollapsed = false

    init(kind: EntryKind, instanceID: UUID? = nil, entityID: String = "", displayName: String = "") {
        self.kind = kind
        self.instanceID = instanceID
        self.entityID = entityID
        self.displayName = displayName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(EntryKind.self, forKey: .kind) ?? .entity
        instanceID = try c.decodeIfPresent(UUID.self, forKey: .instanceID)
        entityID = try c.decodeIfPresent(String.self, forKey: .entityID) ?? ""
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        showAsDuration = try c.decodeIfPresent(Bool.self, forKey: .showAsDuration) ?? false
        notifyWhenFinished = try c.decodeIfPresent(Bool.self, forKey: .notifyWhenFinished) ?? false
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        collapsible = try c.decodeIfPresent(Bool.self, forKey: .collapsible) ?? true
        startCollapsed = try c.decodeIfPresent(Bool.self, forKey: .startCollapsed) ?? false
    }

    var domain: String {
        entityID.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
    }
}

extension MenuEntry {
    var notifiesWhenFinished: Bool {
        kind == .entity && domain == "sensor" && showAsDuration && notifyWhenFinished
    }
}

/// The current state of a Home Assistant entity, as returned by `/api/states`.
struct HAEntityState: Codable, Hashable, Sendable, Identifiable {
    var entityID: String
    var state: String
    var attributes: [String: JSONValue]
    var lastChanged: String?

    enum CodingKeys: String, CodingKey {
        case entityID = "entity_id"
        case state
        case attributes
        case lastChanged = "last_changed"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entityID = try c.decode(String.self, forKey: .entityID)
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "unknown"
        attributes = try c.decodeIfPresent([String: JSONValue].self, forKey: .attributes) ?? [:]
        lastChanged = try c.decodeIfPresent(String.self, forKey: .lastChanged)
    }

    var id: String { entityID }

    var domain: String {
        entityID.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
    }

    var friendlyName: String? { attributes["friendly_name"]?.stringValue }
    var deviceClass: String? { attributes["device_class"]?.stringValue }
    var supportedFeatures: Int { attributes["supported_features"]?.intValue ?? 0 }
    var isUnavailable: Bool { state == "unavailable" }
    var unit: String? { attributes["unit_of_measurement"]?.stringValue }
    /// True for numbers, and for missing values that may have been numbers earlier.
    var isPossiblyNumeric: Bool { numericValue != nil || isUnavailable || state == "unknown" }
    /// The state as a finite number, or nil ("unavailable", "nan", text…).
    var numericValue: Double? { Double(state).flatMap { $0.isFinite ? $0 : nil } }

    func attr(_ key: String) -> JSONValue? { attributes[key] }
}

/// The menu, broken into renderable blocks.
enum MenuBlock: Identifiable {
    case entity(MenuEntry)
    case divider(UUID)
    case group(MenuEntry, [MenuEntry])

    var id: UUID {
        switch self {
        case .entity(let e): return e.id
        case .divider(let id): return id
        case .group(let g, _): return g.id
        }
    }
}

enum MenuLayout {
    static func blocks(_ items: [MenuEntry]) -> [MenuBlock] {
        var out: [MenuBlock] = []
        var currentGroup: MenuEntry?
        var children: [MenuEntry] = []

        func flush() {
            if let g = currentGroup { out.append(.group(g, children)) }
            currentGroup = nil
            children = []
        }

        for item in items {
            switch item.kind {
            case .entity:
                if currentGroup != nil { children.append(item) } else { out.append(.entity(item)) }
            case .divider:
                flush()
                out.append(.divider(item.id))
            case .group:
                flush()
                currentGroup = item
            }
        }
        flush()
        return out
    }

    /// IDs of entities that sit inside a group (used to indent them in Settings).
    static func groupedEntityIDs(_ items: [MenuEntry]) -> Set<UUID> {
        var result = Set<UUID>()
        for block in blocks(items) {
            if case .group(_, let children) = block {
                children.forEach { result.insert($0.id) }
            }
        }
        return result
    }
}
