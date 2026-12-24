import AppKit
import SwiftUI

struct SyncSettingsSection: View {
    @Environment(ConfigStore.self) private var config
    @Environment(SettingsSync.self) private var sync

    private struct Choice {
        var folder: URL
        var remote: SharedSettingsFile
    }

    @State private var choice: Choice?
    @State private var isWorking = false
    @State private var setupError: String?

    var body: some View {
        Section {
            if let folder = sync.folder {
                Toggle("Sync settings between Macs", isOn: Binding(get: { true }, set: { if !$0 { sync.turnOff() } }))
                LabeledContent("Location") {
                    HStack {
                        Text(name(of: folder)).lineLimit(1).truncationMode(.middle)
                        Button("Show in Finder") {
                            NSWorkspace.shared.open(folder)
                        }
                    }
                }
                status
            } else {
                LabeledContent("Sync settings between Macs") {
                    HStack {
                        if isWorking { ProgressView().controlSize(.small) }
                        Button("Use iCloud Drive") { turnOn(SettingsSync.iCloudFolder) }
                            .disabled(!SettingsSync.iCloudAvailable)
                            .help(SettingsSync.iCloudAvailable ? "" : "iCloud Drive is turned off on this Mac")
                        Button("Choose Folder…", action: chooseFolder)
                    }
                    .disabled(isWorking)
                }
                if let setupError {
                    Text(setupError).font(.caption).foregroundStyle(.red)
                }
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("Syncs menu items and instance names and URLs. Access tokens stay on this Mac, so enter one for each instance on each Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .alert("This folder already has HassMenu settings", isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), presenting: choice) { choice in
            Button("Use Shared Settings") { finish(choice, useShared: true) }
            Button("Use This Mac’s Settings") { finish(choice, useShared: false) }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text("The shared settings have \(choice.remote.content.items.count) menu items; this Mac has \(config.items.count). The settings you don’t use are saved as a backup on this Mac.")
        }
    }

    @ViewBuilder
    private var status: some View {
        if let error = sync.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        } else if let date = sync.lastSynced {
            Label("Checked at \(date.formatted(date: .omitted, time: .standard))", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Label("Checking…", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func name(of folder: URL) -> String {
        if folder.path == SettingsSync.iCloudFolder.path { return "iCloud Drive › HassMenu" }
        return (folder.path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Sync Here"
        panel.message = "Choose a folder that is synced between your Macs."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        turnOn(url)
    }

    private func turnOn(_ folder: URL) {
        isWorking = true
        setupError = nil
        Task {
            defer { isWorking = false }
            do {
                if let remote = try await sync.turnOn(folder: folder) {
                    choice = Choice(folder: folder, remote: remote)
                }
            } catch {
                setupError = error.localizedDescription
            }
        }
    }

    private func finish(_ choice: Choice, useShared: Bool) {
        Task { await sync.turnOn(folder: choice.folder, remote: choice.remote, useShared: useShared) }
    }
}
