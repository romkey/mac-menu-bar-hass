import SwiftUI

@main
struct HassMenuApp: App {
    @State private var config: ConfigStore
    @State private var store: EntityStore
    @State private var sync: SettingsSync

    init() {
        let config = ConfigStore()
        let store = EntityStore(config: config, history: HistoryStore())
        _config = State(initialValue: config)
        _store = State(initialValue: store)
        let sync = SettingsSync(config: config)
        _sync = State(initialValue: sync)
        sync.start()
        store.startPolling()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environment(config)
                .environment(store)
        } label: {
            Image(systemName: store.instanceErrors.isEmpty ? "house.fill" : "house.slash.fill")
        }
        .menuBarExtraStyle(.window)

        Window("HassMenu Settings", id: SettingsView.windowID) {
            SettingsView()
                .environment(config)
                .environment(store)
                .environment(sync)
        }
        .defaultLaunchBehavior(Self.debugPreview ? .presented : .suppressed)
        .defaultSize(width: 860, height: 580)
        .windowResizability(.contentMinSize)

        // Debug aid: HASSMENU_PREVIEW=1 shows the menu panel in an ordinary window.
        Window("HassMenu Preview", id: "preview") {
            MenuContentView()
                .environment(config)
                .environment(store)
        }
        .defaultLaunchBehavior(Self.debugPreview ? .presented : .suppressed)
        .windowResizability(.contentSize)
    }

    static let debugPreview = ProcessInfo.processInfo.environment["HASSMENU_PREVIEW"] == "1"
}
