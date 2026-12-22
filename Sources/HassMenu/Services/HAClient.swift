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

    private func makeRequest(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path))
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

    /// Calls a service. Returns the states Home Assistant reports as changed.
    @discardableResult
    func callService(domain: String, service: String, data: [String: JSONValue]) async throws -> [HAEntityState] {
        let body = try JSONEncoder().encode(data)
        let response = try await send(makeRequest("api/services/\(domain)/\(service)", method: "POST", body: body))
        return (try? JSONDecoder().decode([HAEntityState].self, from: response)) ?? []
    }
}
