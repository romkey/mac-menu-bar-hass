import Foundation
import UserNotifications

/// Works out when a remaining-time sensor finishes, from successive readings.
struct FinishTracker {
    /// When each running timer is due to end, going by its latest reading.
    private var expectedEnd: [String: Date] = [:]

    /// Takes a new reading and returns true if the timer has just finished.
    /// `remaining` is in seconds; nil means the sensor has no value.
    mutating func update(_ key: String, remaining: Double?, at now: Date) -> Bool {
        if let remaining, remaining > 0 {
            expectedEnd[key] = now.addingTimeInterval(remaining)
            return false
        }
        // Not seen running, so this is just an idle sensor.
        guard let end = expectedEnd[key] else { return false }
        // Some appliances go unavailable when they finish, but so does everything when Home Assistant
        // restarts. Without a value, wait until the timer should have ended.
        if remaining == nil, now < end { return false }
        expectedEnd[key] = nil
        return true
    }

    /// Forgets timers that are no longer being watched.
    mutating func keep(only keys: Set<String>) {
        expectedEnd = expectedEnd.filter { keys.contains($0.key) }
    }
}

/// Shows a notification on this Mac when a duration sensor finishes.
@MainActor
final class FinishNotifier: NSObject, UNUserNotificationCenterDelegate {
    private var tracker = FinishTracker()
    private var askedPermission = false

    /// Nil when running outside an app bundle (`swift run`), where the framework would crash.
    private nonisolated static var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    override init() {
        super.init()
        Self.center?.delegate = self
    }

    /// `fetched` holds only fresh states, by `EntityStore.key`.
    func update(entries: [MenuEntry], fetched: [String: HAEntityState], at now: Date = Date()) {
        let watched = Dictionary(entries.filter(\.notifiesWhenFinished)
            .map { (EntityStore.key($0.instanceID, $0.entityID), $0) }, uniquingKeysWith: { a, _ in a })
        tracker.keep(only: Set(watched.keys))
        guard !watched.isEmpty else { return }
        askPermission()

        for (key, entry) in watched {
            guard let state = fetched[key] else { continue }
            let remaining = state.numericValue.map { $0 * StateFormatter.secondsPerUnit(state.unit) }
            if tracker.update(key, remaining: remaining, at: now) {
                post(name: Self.name(entry, state), key: key)
            }
        }
    }

    static func name(_ entry: MenuEntry, _ state: HAEntityState) -> String {
        if !entry.displayName.isEmpty { return entry.displayName }
        if let name = state.friendlyName, !name.isEmpty { return name }
        return entry.entityID
    }

    /// macOS shows its prompt only the first time. Asking here also covers Macs that got the option through sync.
    private func askPermission() {
        guard !askedPermission, let center = Self.center else { return }
        askedPermission = true
        center.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error { NSLog("HassMenu: notifications not allowed: \(error.localizedDescription)") }
        }
    }

    private func post(name: String, key: String) {
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = "Finished"
        content.sound = .default
        // Reusing the identifier replaces the previous notification for the same sensor.
        let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
        Self.center?.add(request) { error in
            if let error { NSLog("HassMenu: failed to show a notification: \(error.localizedDescription)") }
        }
    }

    nonisolated static func isDenied() async -> Bool {
        await center?.notificationSettings().authorizationStatus == .denied
    }

    // Without this, macOS hides notifications while the app's own window is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
