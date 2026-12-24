import Foundation

enum HAError: LocalizedError, Sendable {
    case invalidConfiguration
    case unauthorized
    case notFound
    case http(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "Missing or invalid URL / access token"
        case .unauthorized: return "Unauthorized — check the access token"
        case .notFound: return "Entity not found"
        case .http(let code, let body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(trimmed.prefix(120))"
        case .invalidResponse: return "Unexpected response from Home Assistant"
        }
    }
}

struct HAServerInfo: Decodable, Sendable {
    var locationName: String?
    var version: String?

    enum CodingKeys: String, CodingKey {
        case locationName = "location_name"
        case version
    }
}

/// Minimal Home Assistant REST API client.
struct HAClient: Sendable {
    let baseURL: URL
    let token: String

    init?(instance: HAInstance) {
        var s = instance.url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/api") { s.removeLast(4) }
        if !s.isEmpty, !s.contains("://") { s = "http://" + s }
        let t = instance.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let url = URL(string: s), let host = url.host(), !host.isEmpty else { return nil }
        baseURL = url
        token = t
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private func makeRequest(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
                             body: Data? = nil) -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HAError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw HAError.unauthorized
        case 404: throw HAError.notFound
        default: throw HAError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
    }

    func serverInfo() async throws -> HAServerInfo {
        let data = try await send(makeRequest("api/config"))
        return try JSONDecoder().decode(HAServerInfo.self, from: data)
    }

    func allStates() async throws -> [HAEntityState] {
        let data = try await send(makeRequest("api/states"))
        return try JSONDecoder().decode([HAEntityState].self, from: data)
    }

    func state(of entityID: String) async throws -> HAEntityState {
        let data = try await send(makeRequest("api/states/\(entityID)"))
        return try JSONDecoder().decode(HAEntityState.self, from: data)
    }

    /// Recorded state changes since `start`, by entity ID. Entities Home Assistant doesn't record are left out.
    func history(of entityIDs: [String], since start: Date) async throws -> [String: [HistorySample]] {
        let data = try await send(makeRequest(
            "api/history/period/\(start.formatted(.iso8601))",
            query: [
                URLQueryItem(name: "filter_entity_id", value: entityIDs.joined(separator: ",")),
                URLQueryItem(name: "end_time", value: Date().formatted(.iso8601)),
                URLQueryItem(name: "minimal_response", value: nil),
                URLQueryItem(name: "no_attributes", value: nil),
            ]))
        return try Self.parseHistory(data)
    }

    static func parseHistory(_ data: Data) throws -> [String: [HistorySample]] {
        // In a minimal response only the first and last items of each list carry the entity ID.
        struct Item: Decodable {
            var entity_id: String?
            var state: String?
            var last_changed: String?
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()

        var out: [String: [HistorySample]] = [:]
        for list in try JSONDecoder().decode([[Item]].self, from: data) {
            guard let id = list.first?.entity_id else { continue }
            out[id] = list.compactMap { item in
                guard let changed = item.last_changed,
                      let date = fractional.date(from: changed) ?? whole.date(from: changed) else { return nil }
                let value = item.state.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
                return HistorySample(time: date.timeIntervalSince1970, value: value)
            }.sorted { $0.time < $1.time }
        }
        return out
    }

    /// Calls a service. Returns the states Home Assistant reports as changed.
    @discardableResult
    func callService(domain: String, service: String, data: [String: JSONValue]) async throws -> [HAEntityState] {
        let body = try JSONEncoder().encode(data)
        let response = try await send(makeRequest("api/services/\(domain)/\(service)", method: "POST", body: body))
        return (try? JSONDecoder().decode([HAEntityState].self, from: response)) ?? []
    }
}
