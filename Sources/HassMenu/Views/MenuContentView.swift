import AppKit
import SwiftUI

/// The panel shown when clicking the menu bar icon.
struct MenuContentView: View {
    @Environment(ConfigStore.self) private var config
    @Environment(EntityStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    @State private var contentHeight: CGFloat = 0
    @State private var collapsedOverrides: [UUID: Bool] = [:]

    private var maxHeight: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 800) * 0.8
    }

    var body: some View {
        VStack(spacing: 0) {
            instanceWarnings

            if config.items.isEmpty {
                emptyState
            } else {
                ScrollView {
                    menuItems
                        .padding(.vertical, 6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(contentHeight, 40), maxHeight))
            }

            Divider()
            footer
        }
        .frame(width: 360)
        .task { await store.refresh() }
    }

    // MARK: Sections

    @ViewBuilder
    private var instanceWarnings: some View {
        let failing = config.instances.filter { store.instanceErrors[$0.id] != nil }
        if !failing.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(failing) { inst in
                    Label("\(inst.displayName): \(store.instanceErrors[inst.id] ?? "")",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
        }
    }

    private var menuItems: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MenuLayout.blocks(config.items)) { block in
                switch block {
                case .entity(let entry):
                    EntityRowView(entry: entry)
                case .divider:
                    Divider().padding(.vertical, 5).padding(.horizontal, 12)
                case .group(let header, let children):
                    let collapsed = header.collapsible && (collapsedOverrides[header.id] ?? header.startCollapsed)
                    GroupHeaderView(entry: header, count: children.count, collapsed: collapsed) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            collapsedOverrides[header.id] = !collapsed
                        }
                    }
                    if !collapsed {
                        ForEach(children) { EntityRowView(entry: $0) }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "house")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("Nothing here yet").font(.headline)
            Text(config.instances.isEmpty
                 ? "Add a Home Assistant instance, then choose entities to show."
                 : "Choose entities to show in Settings → Menu Items.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Settings…") { openSettings() }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(store.isRefreshing)
            .help("Refresh now")

            if let updated = store.lastUpdated {
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Settings…") { openSettings() }
                .keyboardShortcut(",", modifiers: .command)
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func openSettings() {
        openWindow(id: SettingsView.windowID)
        NSApp.activate()
    }
}

struct GroupHeaderView: View {
    let entry: MenuEntry
    let count: Int
    let collapsed: Bool
    let toggle: () -> Void

    var body: some View {
        if entry.collapsible {
            Button(action: toggle) { label }
                .buttonStyle(.plain)
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if !entry.icon.isEmpty {
                Image(systemName: Icons.safe(entry.icon))
            }
            Text(entry.displayName.isEmpty ? "Group" : entry.displayName)
            Spacer()
            if entry.collapsible {
                if collapsed {
                    Text("\(count)").monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
    }
}
