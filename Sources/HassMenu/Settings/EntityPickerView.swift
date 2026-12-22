import SwiftUI

/// Sheet that lists every entity on an instance so the user can pick some.
struct EntityPickerView: View {
    let allowsMultiple: Bool
    let initialInstance: UUID?
    let onAdd: (UUID, [String]) -> Void

    @Environment(ConfigStore.self) private var config
    @Environment(\.dismiss) private var dismiss

    @State private var instanceID: UUID?
    @State private var entities: [HAEntityState] = []
    @State private var loading = false
    @State private var error: String?
    @State private var search = ""
    @State private var domain = ""
    @State private var selected: Set<String> = []

    init(allowsMultiple: Bool, initialInstance: UUID?, onAdd: @escaping (UUID, [String]) -> Void) {
        self.allowsMultiple = allowsMultiple
        self.initialInstance = initialInstance
        self.onAdd = onAdd
        _instanceID = State(initialValue: initialInstance)
    }

    private var domains: [String] {
        Array(Set(entities.map(\.domain))).sorted()
    }

    private var filtered: [HAEntityState] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return entities.filter { e in
            (domain.isEmpty || e.domain == domain) &&
                (q.isEmpty || e.entityID.lowercased().contains(q) || (e.friendlyName?.lowercased().contains(q) ?? false))
        }
    }

    private var alreadyAdded: Set<String> {
        Set(config.items.filter { $0.kind == .entity && $0.instanceID == instanceID }.map(\.entityID))
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Picker("Instance", selection: $instanceID) {
                    ForEach(config.instances) { Text($0.displayName).tag(UUID?.some($0.id)) }
                }
                .frame(maxWidth: 260)
                Picker("Domain", selection: $domain) {
                    Text("All").tag("")
                    Divider()
                    ForEach(domains, id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: 220)
                Spacer()
            }

            TextField("Search by name or entity ID", text: $search)
                .textFieldStyle(.roundedBorder)

            ZStack {
                List(filtered, selection: $selected) { e in
                    HStack(spacing: 8) {
                        Image(systemName: Icons.safe(Icons.defaultSymbol(domain: e.domain, state: e)))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.friendlyName ?? e.entityID).lineLimit(1)
                            Text(e.entityID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if alreadyAdded.contains(e.entityID) {
                            Text("In menu").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(StateFormatter.display(e))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .tag(e.entityID)
                }
                .onChange(of: selected) { old, new in
                    if !allowsMultiple, new.count > 1 {
                        selected = new.subtracting(old).isEmpty ? [new.first!] : new.subtracting(old)
                    }
                }

                if loading {
                    ProgressView()
                } else if let error {
                    ContentUnavailableView("Couldn’t Load Entities", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if instanceID == nil {
                    ContentUnavailableView("Choose an Instance", systemImage: "server.rack")
                }
            }

            HStack {
                Text(allowsMultiple ? "\(selected.count) selected · \(filtered.count) shown"
                                    : "\(filtered.count) shown")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(allowsMultiple ? "Add" : "Choose") { commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || instanceID == nil)
            }
        }
        .padding()
        .frame(width: 600, height: 540)
        .task(id: instanceID) { await load() }
    }

    private func load() async {
        if instanceID == nil { instanceID = config.instances.first?.id }
        guard let instance = config.instance(id: instanceID) else { return }
        selected = []
        entities = []
        error = nil
        guard let client = HAClient(instance: instance) else {
            error = HAError.invalidConfiguration.localizedDescription
            return
        }
        loading = true
        defer { loading = false }
        do {
            entities = try await client.allStates().sorted {
                ($0.friendlyName ?? $0.entityID).localizedCaseInsensitiveCompare($1.friendlyName ?? $1.entityID) == .orderedAscending
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func commit() {
        guard let instanceID else { return }
        // Preserve the order the entities are listed in.
        let ids = filtered.map(\.entityID).filter { selected.contains($0) }
            + selected.filter { id in !filtered.contains { $0.entityID == id } }
        onAdd(instanceID, ids)
        dismiss()
    }
}
