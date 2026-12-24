import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    static let windowID = "settings"

    @Environment(ConfigStore.self) private var config
    @Environment(EntityStore.self) private var store

    var body: some View {
        TabView {
            MenuItemsSettingsView()
                .tabItem { Label("Menu Items", systemImage: "list.bullet.rectangle") }
            InstancesSettingsView()
                .tabItem { Label("Instances", systemImage: "server.rack") }
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(minWidth: 760, minHeight: 480)
        // Show a Dock icon + main menu (Edit → Paste etc.) while Settings is open.
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
        // Refresh states shortly after edits settle, rather than on every keystroke.
        .task(id: config.items) { await debouncedRefresh() }
        .task(id: config.instances) { await debouncedRefresh() }
    }

    private func debouncedRefresh() async {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        await store.refresh()
    }
}

// MARK: - Shared list footer

struct ListEditBar<AddContent: View>: View {
    @ViewBuilder let add: () -> AddContent
    let removeDisabled: Bool
    let remove: () -> Void
    var extra: AnyView? = nil

    var body: some View {
        HStack(spacing: 0) {
            add()
            Divider().frame(height: 16)
            Button(action: remove) {
                Image(systemName: "minus").frame(width: 24, height: 20)
            }
            .disabled(removeDisabled)
            Divider().frame(height: 16)
            Spacer()
            if let extra { extra }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @Environment(ConfigStore.self) private var config
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    private let intervals: [(Double, String)] = [
        (5, "5 seconds"), (10, "10 seconds"), (15, "15 seconds"), (30, "30 seconds"),
        (60, "1 minute"), (300, "5 minutes"),
    ]

    var body: some View {
        @Bindable var config = config
        Form {
            Section("Updates") {
                Picker("Refresh entity states every", selection: $config.refreshInterval) {
                    ForEach(intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
            }
            SyncSettingsSection()
            Section("Startup") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Configuration") {
                LabeledContent("Config file") {
                    Text(ConfigStore.fileURL.path(percentEncoded: false))
                        .textSelection(.enabled)
                        .font(.caption)
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.fileURL])
                }
                Text("Access tokens are stored in this file, readable only by your user account.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let err = config.loadError {
                    Text("The config file could not be read (\(err)). A copy was saved as config.unreadable.json.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }
}
