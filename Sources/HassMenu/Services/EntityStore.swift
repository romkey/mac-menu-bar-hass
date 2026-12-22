import Foundation
import Observation

private struct InstanceFetchResult: Sendable {
    var instanceID: UUID
    var states: [String: HAEntityState] = [:]
    var entityErrors: [String: String] = [:]
    var instanceError: String?
}

/// Holds live entity states for every configured menu entry and polls Home Assistant.
@MainActor
@Observable
final class EntityStore {
    private(set) var states: [String: HAEntityState] = [:]
    private(set) var entityErrors: [String: String] = [:]
    private(set) var instanceErrors: [UUID: String] = [:]
    private(set) var lastUpdated: Date?
    private(set) var isRefreshing = false

    @ObservationIgnored let config: ConfigStore
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(config: ConfigStore) {
        self.config = config
    }

    static func key(_ instanceID: UUID?, _ entityID: String) -> String {
        "\(instanceID?.uuidString ?? "-")|\(entityID)"
    }

    func state(for entry: MenuEntry) -> HAEntityState? {
        states[Self.key(entry.instanceID, entry.entityID)]
    }

    func error(for entry: MenuEntry) -> String? {
        entityErrors[Self.key(entry.instanceID, entry.entityID)]
    }

    // MARK: Polling

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let interval = max(2, self.config.refreshInterval)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func refresh() async {
        if isRefreshing { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let entries = config.items.filter { $0.kind == .entity && !$0.entityID.isEmpty }
        let byInstance = Dictionary(grouping: entries, by: { $0.instanceID })

        var newStates: [String: HAEntityState] = [:]
        var newEntityErrors: [String: String] = [:]
        var newInstanceErrors: [UUID: String] = [:]
        var jobs: [(UUID, HAClient, [String])] = []

        for (instanceID, group) in byInstance {
            guard let instanceID, let instance = config.instance(id: instanceID) else {
                for e in group { newEntityErrors[Self.key(e.instanceID, e.entityID)] = "No Home Assistant instance selected" }
                continue
            }
            guard let client = HAClient(instance: instance) else {
                newInstanceErrors[instanceID] = HAError.invalidConfiguration.localizedDescription
                for e in group { newEntityErrors[Self.key(instanceID, e.entityID)] = HAError.invalidConfiguration.localizedDescription }
                continue
            }
            jobs.append((instanceID, client, Array(Set(group.map(\.entityID)))))
        }

        let tasks = jobs.map { job in
            Task.detached { await Self.fetch(client: job.1, instanceID: job.0, entityIDs: job.2) }
        }
        var results: [InstanceFetchResult] = []
        for task in tasks { results.append(await task.value) }

        for r in results {
            if let err = r.instanceError {
                newInstanceErrors[r.instanceID] = err
                // Keep showing the last known states, but flag the failure.
                for (key, value) in states where key.hasPrefix(r.instanceID.uuidString) {
                    newStates[key] = value
                    newEntityErrors[key] = err
                }
            }
            for (id, s) in r.states { newStates[Self.key(r.instanceID, id)] = s }
            for (id, e) in r.entityErrors { newEntityErrors[Self.key(r.instanceID, id)] = e }
        }

        states = newStates
        entityErrors = newEntityErrors
        instanceErrors = newInstanceErrors
        lastUpdated = Date()
    }

    private nonisolated static func fetch(client: HAClient, instanceID: UUID, entityIDs: [String]) async -> InstanceFetchResult {
        var result = InstanceFetchResult(instanceID: instanceID)
        do {
            if entityIDs.count > 15 {
                // One bulk request is cheaper than many single ones.
                let all = try await client.allStates()
                let byID = Dictionary(all.map { ($0.entityID, $0) }, uniquingKeysWith: { a, _ in a })
                for id in entityIDs {
                    if let s = byID[id] { result.states[id] = s } else { result.entityErrors[id] = HAError.notFound.localizedDescription }
                }
            } else {
                let tasks = entityIDs.map { id in
                    (id, Task.detached { try await client.state(of: id) })
                }
                for (id, task) in tasks {
                    switch await task.result {
                    case .success(let s): result.states[id] = s
                    case .failure(let error):
                        if case HAError.notFound = error {
                            result.entityErrors[id] = error.localizedDescription
                        } else {
                            result.instanceError = error.localizedDescription
                        }
                    }
                }
            }
        } catch {
            result.instanceError = error.localizedDescription
        }
        return result
    }

    private func refreshEntity(_ entry: MenuEntry, clearError: Bool = true) async {
        guard let instance = config.instance(id: entry.instanceID), let client = HAClient(instance: instance) else { return }
        let key = Self.key(entry.instanceID, entry.entityID)
        do {
            states[key] = try await client.state(of: entry.entityID)
            if clearError { entityErrors[key] = nil }
        } catch {
            entityErrors[key] = error.localizedDescription
        }
    }

    // MARK: Control

    /// Calls a Home Assistant service targeting the entry's entity.
    func call(_ entry: MenuEntry, service: String, domain: String? = nil,
              data: [String: JSONValue] = [:], optimisticState: String? = nil) {
        guard let instanceID = entry.instanceID,
              let instance = config.instance(id: instanceID),
              let client = HAClient(instance: instance) else { return }
        let serviceDomain = domain ?? entry.domain
        var payload = data
        payload["entity_id"] = .string(entry.entityID)
        let key = Self.key(instanceID, entry.entityID)

        if let optimisticState, var s = states[key] {
            s.state = optimisticState
            states[key] = s
        }

        Task {
            var failed = false
            do {
                let changed = try await client.callService(domain: serviceDomain, service: service, data: payload)
                for s in changed {
                    let k = Self.key(instanceID, s.entityID)
                    if states[k] != nil { states[k] = s }
                }
                entityErrors[key] = nil
                // Some devices report their new state a moment later.
                try? await Task.sleep(for: .milliseconds(800))
            } catch {
                entityErrors[key] = error.localizedDescription
                failed = true
            }
            await refreshEntity(entry, clearError: !failed)
        }
    }
}
