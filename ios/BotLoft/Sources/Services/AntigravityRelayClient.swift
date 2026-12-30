import Foundation

public struct AntigravityRelayCredentials: Codable, Sendable, Equatable {
    public let baseURL: String
    public let token: String

    public init(baseURL: String, token: String) throws {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !token.isEmpty, token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw AntigravityRelayError.invalidConfiguration
        }
        self.baseURL = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.token = token
    }

    func url(_ path: String) throws -> URL {
        guard let url = URL(string: baseURL + path) else { throw AntigravityRelayError.invalidConfiguration }
        return url
    }
}

public enum AntigravityRelayError: LocalizedError {
    case invalidConfiguration, unauthorized, invalidResponse, interrupted(String, String), failed, cancelled, missingTurn

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "Enter a valid HTTPS relay URL and token."
        case .unauthorized: return "Antigravity relay token was rejected."
        case .invalidResponse: return "Antigravity relay returned an invalid response."
        case .interrupted: return "Antigravity stream stopped; checking the original turn."
        case .failed: return "Antigravity generation failed. Check the original turn before retrying."
        case .cancelled: return "Antigravity generation was cancelled."
        case .missingTurn: return "The relay did not find this turn. It will not be resent automatically."
        }
    }
}

public struct AntigravityRelayModel: Decodable, Sendable, Equatable, Identifiable {
    public static let defaultId = "gemini-4-neon-high"
    public let id: String
    public let name: String
    public var group: String {
        if id.hasPrefix("gemini-") { return "Gemini" }
        if id.hasPrefix("claude-") { return "Claude" }
        return "Other"
    }
}

public struct AntigravityRelayUsage: Decodable, Sendable, Hashable {
    public let category: String
    public let name: String
    public let percent: String
    public let resetAt: String
    enum CodingKeys: String, CodingKey {
        case category, name, percent
        case resetAt = "reset_at"
    }
}

public struct AntigravityRelayReadback: Decodable, Sendable {
    public let id: String
    public let conversationId: String
    public let status: String
    public let text: String

    enum CodingKeys: String, CodingKey {
        case id, status, text
        case conversationId = "conversation_id"
    }
}

public enum AntigravityRelayEvent: Equatable {
    case start(id: String, conversationId: String)
    case delta(id: String, text: String)
    case done(id: String, text: String)
    case error(id: String, status: String)
}

public struct AntigravitySSEParser {
    private var eventName = ""
    private var dataLines: [String] = []

    public init() {}

    public mutating func push(line: String) -> AntigravityRelayEvent? {
        let clean = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if clean.isEmpty {
            defer { eventName = ""; dataLines.removeAll(keepingCapacity: true) }
            guard !dataLines.isEmpty, let data = dataLines.joined(separator: "\n").data(using: .utf8),
                  let payload = try? JSONDecoder().decode(Payload.self, from: data),
                  let id = payload.id else { return nil }
            switch eventName {
            case "start":
                guard let conversation = payload.conversationId else { return nil }
                return .start(id: id, conversationId: conversation)
            case "delta": return .delta(id: id, text: payload.text ?? "")
            case "done": return .done(id: id, text: payload.text ?? "")
            case "error": return .error(id: id, status: payload.status ?? "failed")
            default: return nil
            }
        }
        if clean.hasPrefix(":") { return nil }
        if clean.hasPrefix("event:") {
            eventName = String(clean.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        } else if clean.hasPrefix("data:") {
            var value = String(clean.dropFirst(5))
            if value.hasPrefix(" ") { value.removeFirst() }
            dataLines.append(value)
        }
        return nil
    }

    private struct Payload: Decodable {
        let id: String?
        let conversationId: String?
        let text: String?
        let status: String?
        enum CodingKeys: String, CodingKey {
            case id, text, status
            case conversationId = "conversation_id"
        }
    }
}

public actor AntigravityRelayClient {
    public static let shared = AntigravityRelayClient()
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    private func request(_ credentials: AntigravityRelayCredentials, path: String, method: String = "GET") throws -> URLRequest {
        var request = URLRequest(url: try credentials.url(path))
        request.httpMethod = method
        request.timeoutInterval = 240
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func checked(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw AntigravityRelayError.invalidResponse }
        if http.statusCode == 401 { throw AntigravityRelayError.unauthorized }
        if http.statusCode == 404 { throw AntigravityRelayError.missingTurn }
        guard (200..<300).contains(http.statusCode) else { throw AntigravityRelayError.invalidResponse }
    }

    public func verify(_ credentials: AntigravityRelayCredentials) async throws {
        let request = try request(credentials, path: "/v1/chat/botloft-probe-\(UUID().uuidString)")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 404 else {
            try checked(response)
            throw AntigravityRelayError.invalidResponse
        }
        let probe = try? JSONDecoder().decode([String: String].self, from: data)
        guard probe?["error"] == "not found" else { throw AntigravityRelayError.invalidResponse }
    }

    public func models(credentials: AntigravityRelayCredentials) async throws -> [AntigravityRelayModel] {
        let (data, response) = try await session.data(for: request(credentials, path: "/v1/models"))
        try checked(response)
        return try JSONDecoder().decode(ModelsResponse.self, from: data).models
    }

    public func usage(credentials: AntigravityRelayCredentials) async throws -> [AntigravityRelayUsage] {
        let (data, response) = try await session.data(for: request(credentials, path: "/v1/usage"))
        try checked(response)
        return try JSONDecoder().decode(UsageResponse.self, from: data).usage
    }

    private struct ModelsResponse: Decodable { let models: [AntigravityRelayModel] }
    private struct UsageResponse: Decodable { let usage: [AntigravityRelayUsage] }

    public func send(credentials: AntigravityRelayCredentials, conversationId: String, turnId: String,
                     text: String, agent: String? = nil, model: String? = nil, effort: String? = nil,
                     onPartial: @escaping @Sendable (String) async -> Void) async throws -> String {
        var request = try request(credentials, path: "/v1/chat", method: "POST")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["id": turnId, "conversation_id": conversationId, "message": text]
        if let agent, !agent.isEmpty { body["agent"] = agent }
        if let model, !model.isEmpty { body["model"] = model }
        if let effort, !effort.isEmpty { body["effort"] = effort }
        request.httpBody = try JSONEncoder().encode(body)
        let (bytes, response) = try await session.bytes(for: request)
        try checked(response)
        var parser = AntigravitySSEParser()
        var acknowledged = false
        var partial = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let event = parser.push(line: line) else { continue }
            switch event {
            case .start(let id, let sid):
                guard id == turnId, sid == conversationId else { throw AntigravityRelayError.invalidResponse }
                acknowledged = true
            case .delta(let id, let text):
                guard id == turnId, acknowledged else { throw AntigravityRelayError.invalidResponse }
                partial += text
                await onPartial(partial)
            case .done(let id, let final):
                guard id == turnId, acknowledged else { throw AntigravityRelayError.invalidResponse }
                return final
            case .error(let id, let status):
                guard id == turnId else { throw AntigravityRelayError.invalidResponse }
                throw status == "cancelled" ? AntigravityRelayError.cancelled : AntigravityRelayError.failed
            }
        }
        throw AntigravityRelayError.interrupted(turnId, partial)
    }

    public func readback(credentials: AntigravityRelayCredentials, turnId: String) async throws -> AntigravityRelayReadback {
        let (data, response) = try await session.data(for: request(credentials, path: "/v1/chat/\(turnId)"))
        try checked(response)
        let result = try JSONDecoder().decode(AntigravityRelayReadback.self, from: data)
        guard result.id == turnId else { throw AntigravityRelayError.invalidResponse }
        return result
    }

    public func cancel(credentials: AntigravityRelayCredentials, turnId: String) async {
        guard let request = try? request(credentials, path: "/v1/chat/\(turnId)", method: "DELETE") else { return }
        _ = try? await session.data(for: request)
    }
}
