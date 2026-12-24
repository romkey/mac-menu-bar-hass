import SwiftUI

struct MenuItemsSettingsView: View {
    @Environment(ConfigStore.self) private var config
    @Environment(EntityStore.self) private var store

    @State private var selection: Set<UUID> = []
    @State private var showingPicker = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                itemList
                ListEditBar(add: { addMenu }, removeDisabled: selection.isEmpty, remove: removeSelected,
                            extra: AnyView(moveButtons))
            }
            .frame(width: 340)

            Divider()

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showingPicker) {
            EntityPickerView(allowsMultiple: true, initialInstance: lastUsedInstance) { instanceID, ids in
                insert(ids.map { MenuEntry(kind: .entity, instanceID: instanceID, entityID: $0) })
            }
        }
    }

    // MARK: List

    private var itemList: some View {
        let grouped = MenuLayout.groupedEntityIDs(config.items)
        return List(selection: $selection) {
            ForEach(config.items) { item in
                ItemListRow(item: item, indented: grouped.contains(item.id))
                    .tag(item.id)
            }
            .onMove { config.items.move(fromOffsets: $0, toOffset: $1) }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button("Duplicate") { duplicate(ids) }
            Divider()
            Button("Delete", role: .destructive) {
                selection = ids
                removeSelected()
            }
        }
        .onDeleteCommand(perform: removeSelected)
        .overlay {
            if config.items.isEmpty {
                ContentUnavailableView(
                    "No Menu Items",
                    systemImage: "list.bullet",
                    description: Text("Use + to add entities, groups and dividers. Drag to rearrange.")
                )
            }
        }
    }

    private var addMenu: some View {
        Menu {
            Button("Entities…") { showingPicker = true }
                .disabled(config.instances.isEmpty)
            Button("Entity by ID") {
                insert([MenuEntry(kind: .entity, instanceID: lastUsedInstance)])
            }
            Divider()
            Button("Group Header") { insert([MenuEntry(kind: .group, displayName: "New Group")]) }
            Button("Divider") { insert([MenuEntry(kind: .divider)]) }
        } label: {
            Image(systemName: "plus").frame(width: 24, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var moveButtons: some View {
        HStack(spacing: 0) {
            Button { move(by: -1) } label: { Image(systemName: "arrow.up").frame(width: 24, height: 20) }
                .disabled(selection.count != 1)
                .help("Move up")
            Button { move(by: 1) } label: { Image(systemName: "arrow.down").frame(width: 24, height: 20) }
                .disabled(selection.count != 1)
                .help("Move down")
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if selection.count == 1, let id = selection.first, let binding = config.itemBinding(id) {
            switch binding.wrappedValue.kind {
            case .entity: EntityItemEditor(entry: binding).id(id)
            case .group: GroupItemEditor(entry: binding).id(id)
            case .divider:
                ContentUnavailableView(
                    "Divider",
                    systemImage: "minus",
                    description: Text("Draws a line in the menu. A divider also ends the group above it.")
                )
            }
        } else if selection.count > 1 {
            ContentUnavailableView("\(selection.count) Items Selected", systemImage: "square.stack")
        } else {
            ContentUnavailableView(
                "No Item Selected",
                systemImage: "list.bullet.rectangle",
                description: Text("Entities below a group header belong to that group, until the next divider or group.")
            )
        }
    }

    // MARK: Actions

    private var lastUsedInstance: UUID? {
        config.items.last(where: { $0.kind == .entity && $0.instanceID != nil })?.instanceID
            ?? config.instances.first?.id
    }

    private func insert(_ entries: [MenuEntry]) {
        guard !entries.isEmpty else { return }
        let lastSelected = config.items.lastIndex { selection.contains($0.id) }
        let at = lastSelected.map { $0 + 1 } ?? config.items.endIndex
        config.items.insert(contentsOf: entries, at: at)
        selection = Set(entries.map(\.id))
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        let firstIndex = config.items.firstIndex { selection.contains($0.id) }
        config.items.removeAll { selection.contains($0.id) }
        if let i = firstIndex, !config.items.isEmpty {
            selection = [config.items[min(i, config.items.count - 1)].id]
        } else {
            selection = []
        }
    }

    private func duplicate(_ ids: Set<UUID>) {
        let copies = config.items.filter { ids.contains($0.id) }.map { item -> MenuEntry in
            var copy = item
            copy.id = UUID()
            return copy
        }
        selection = ids
        insert(copies)
    }

    private func move(by offset: Int) {
        guard selection.count == 1, let id = selection.first,
              let i = config.items.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard config.items.indices.contains(j) else { return }
        config.items.swapAt(i, j)
    }
}

// MARK: - Rows

struct ItemListRow: View {
    let item: MenuEntry
    let indented: Bool
    @Environment(ConfigStore.self) private var config
    @Environment(EntityStore.self) private var store

    var body: some View {
        switch item.kind {
        case .entity:
            let state = store.state(for: item)
            HStack(spacing: 8) {
                Image(systemName: Icons.symbol(for: item, state: state))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name(state)).lineLimit(1)
                    Text(detailLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if store.error(for: item) != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help(store.error(for: item) ?? "")
                }
            }
            .padding(.leading, indented ? 18 : 0)
        case .group:
            HStack(spacing: 8) {
                Image(systemName: item.icon.isEmpty ? "folder" : Icons.safe(item.icon))
                    .frame(width: 18)
                Text(item.displayName.isEmpty ? "Group" : item.displayName).bold()
                Spacer()
                if item.collapsible {
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                }
            }
        case .divider:
            HStack {
                Rectangle().fill(.separator).frame(height: 1)
                Text("Divider").font(.caption).foregroundStyle(.secondary)
                Rectangle().fill(.separator).frame(height: 1)
            }
            .padding(.vertical, 4)
        }
    }

    private func name(_ state: HAEntityState?) -> String {
        if !item.displayName.isEmpty { return item.displayName }
        if let n = state?.friendlyName, !n.isEmpty { return n }
        return item.entityID.isEmpty ? "New entity" : item.entityID
    }

    private var detailLine: String {
        let inst = config.instance(id: item.instanceID)?.displayName ?? "No instance"
        let id = item.entityID.isEmpty ? "no entity ID" : item.entityID
        return config.instances.count > 1 ? "\(id) · \(inst)" : id
    }
}

// MARK: - Editors

struct EntityItemEditor: View {
    @Binding var entry: MenuEntry
    @Environment(ConfigStore.self) private var config
    @Environment(EntityStore.self) private var store
    @State private var showingPicker = false
    @State private var notificationsDenied = false

    var body: some View {
        let state = store.state(for: entry)
        Form {
            Section("Entity") {
                Picker("Instance", selection: $entry.instanceID) {
                    Text("None").tag(UUID?.none)
                    ForEach(config.instances) { Text($0.displayName).tag(UUID?.some($0.id)) }
                }
                HStack {
                    TextField("Entity ID", text: $entry.entityID, prompt: Text("light.kitchen"))
                        .autocorrectionDisabled()
                    Button("Choose…") { showingPicker = true }
                        .disabled(entry.instanceID == nil)
                }
                if let err = store.error(for: entry) {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Appearance") {
                TextField("Display name", text: $entry.displayName,
                          prompt: Text(state?.friendlyName ?? "Name from Home Assistant"))
                HStack {
                    TextField("Icon (SF Symbol)", text: $entry.icon,
                              prompt: Text(Icons.defaultSymbol(domain: entry.domain, state: state)))
                        .autocorrectionDisabled()
                    Image(systemName: Icons.symbol(for: entry, state: state))
                        .frame(width: 24)
                }
                Toggle("Read only (show state without controls)", isOn: $entry.readOnly)
                if entry.domain == "sensor", state?.deviceClass != "timestamp" {
                    Toggle(isOn: $entry.showAsDuration) {
                        Text("Show as a duration (hh:mm)")
                        Text("Negative or unavailable values show as “Not running”.")
                    }
                    if entry.showAsDuration {
                        Toggle(isOn: $entry.notifyWhenFinished) {
                            Text("Notify when finished")
                            Text("Shows a notification on this Mac when the time runs out.")
                        }
                        if entry.notifyWhenFinished, notificationsDenied {
                            Label("Notifications are off for HassMenu. Turn them on in System Settings → Notifications.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            Section("Preview") {
                EntityRowView(entry: entry)
                    .padding(.horizontal, -12)
            }
        }
        .formStyle(.grouped)
        // Checked again after each refresh, so it follows changes made in System Settings.
        .task(id: store.lastUpdated) { notificationsDenied = await FinishNotifier.isDenied() }
        .sheet(isPresented: $showingPicker) {
            EntityPickerView(allowsMultiple: false, initialInstance: entry.instanceID) { instanceID, ids in
                entry.instanceID = instanceID
                if let first = ids.first { entry.entityID = first }
            }
        }
    }
}

struct GroupItemEditor: View {
    @Binding var entry: MenuEntry

    var body: some View {
        Form {
            Section {
                TextField("Title", text: $entry.displayName, prompt: Text("Living Room"))
                HStack {
                    TextField("Icon (SF Symbol, optional)", text: $entry.icon, prompt: Text("sofa"))
                        .autocorrectionDisabled()
                    if !entry.icon.isEmpty {
                        Image(systemName: Icons.safe(entry.icon)).frame(width: 24)
                    }
                }
                Toggle("Can be collapsed", isOn: $entry.collapsible)
                Toggle("Start collapsed", isOn: $entry.startCollapsed)
                    .disabled(!entry.collapsible)
            } header: {
                Text("Group")
            } footer: {
                Text("A group contains the entities below it, up to the next divider or group header.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
