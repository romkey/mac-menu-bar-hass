import SwiftUI

struct InstancesSettingsView: View {
    @Environment(ConfigStore.self) private var config
    @State private var selection: UUID?
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(config.instances) { inst in
                        Label(inst.displayName, systemImage: "house")
                            .tag(inst.id)
                    }
                    .onMove { config.instances.move(fromOffsets: $0, toOffset: $1) }
                }
                ListEditBar(add: {
                    Button(action: add) { Image(systemName: "plus").frame(width: 24, height: 20) }
                }, removeDisabled: selection == nil, remove: { confirmDelete = true })
            }
            .frame(width: 220)

            Divider()

            Group {
                if let id = selection, let binding = config.instanceBinding(id) {
                    InstanceEditor(instance: binding)
                        .id(id)
                } else {
                    ContentUnavailableView(
                        "No Instance Selected",
                        systemImage: "server.rack",
                        description: Text("Add a Home Assistant server with the + button.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selection == nil { selection = config.instances.first?.id }
        }
        .confirmationDialog("Delete this instance?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive, action: removeSelected)
        } message: {
            let count = config.items.filter { $0.instanceID == selection }.count
            Text(count > 0 ? "\(count) menu item(s) use it and will stop working." : "This cannot be undone.")
        }
    }

    private func add() {
        let inst = HAInstance(name: config.instances.isEmpty ? "Home" : "")
        config.instances.append(inst)
        selection = inst.id
    }

    private func removeSelected() {
        guard let id = selection, let idx = config.instances.firstIndex(where: { $0.id == id }) else { return }
        config.instances.remove(at: idx)
        selection = config.instances.indices.contains(idx) ? config.instances[idx].id : config.instances.last?.id
    }
}

struct InstanceEditor: View {
    @Binding var instance: HAInstance
    @Environment(ConfigStore.self) private var config

    private enum TestStatus: Equatable {
        case idle, testing, success(String), failure(String)
    }

    @State private var status: TestStatus = .idle
    @State private var showToken = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $instance.name, prompt: Text("Home"))
                TextField("URL", text: $instance.url, prompt: Text("http://homeassistant.local:8123"))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                HStack {
                    Group {
                        if showToken {
                            TextField("Access token", text: $instance.token, prompt: Text("Long-lived access token"))
                        } else {
                            SecureField("Access token", text: $instance.token, prompt: Text("Long-lived access token"))
                        }
                    }
                    .autocorrectionDisabled()
                    Button {
                        showToken.toggle()
                    } label: {
                        Image(systemName: showToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showToken ? "Hide token" : "Show token")
                }
                if config.sync.folder != nil, instance.token.isEmpty {
                    Label("Access tokens aren’t synced. Enter one for this Mac.", systemImage: "key")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("Create a token in Home Assistant under your profile → Security → Long-lived access tokens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Test Connection", action: test)
                        .disabled(status == .testing)
                    switch status {
                    case .idle: EmptyView()
                    case .testing: ProgressView().controlSize(.small)
                    case .success(let msg):
                        Label(msg, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failure(let msg):
                        Label(msg, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: instance.url) { _, _ in status = .idle }
        .onChange(of: instance.token) { _, _ in status = .idle }
    }

    private func test() {
        guard let client = HAClient(instance: instance) else {
            status = .failure(HAError.invalidConfiguration.localizedDescription)
            return
        }
        status = .testing
        Task {
            do {
                let info = try await client.serverInfo()
                var msg = "Connected"
                if let name = info.locationName { msg += " to \(name)" }
                if let v = info.version { msg += " (\(v))" }
                status = .success(msg)
                if instance.name.isEmpty, let name = info.locationName { instance.name = name }
            } catch {
                status = .failure(error.localizedDescription)
            }
        }
    }
}
