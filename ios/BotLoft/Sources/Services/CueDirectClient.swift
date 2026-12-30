// Adapted from ldjx7/multi-agent-account-manager protocol_cue.rs (8cc6a75).
import Foundation

public actor CueDirectClient {
    public static let shared = CueDirectClient()
    private let http = URLSession.shared

    private func request(_ path: String, credentials: CueDirectCredentials?, body: [String: Any]? = nil) throws -> URLRequest {
        guard let url = URL(string: "https://api.manus.im/\(path)") else { throw CueDirectError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("https://cue.im", forHTTPHeaderField: "Origin")
        request.setValue("https://cue.im/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue("manus-agents", forHTTPHeaderField: "x-product-name")
        request.setValue("web", forHTTPHeaderField: "x-client-type")
        request.setValue("zh-CN", forHTTPHeaderField: "x-client-locale")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "x-client-id")
        if let credentials {
            request.setValue(credentials.cookie, forHTTPHeaderField: "Cookie")
            request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return request
    }

    private func json(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await http.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { throw CueDirectError.invalidResponse }
        if [401, 403].contains(httpResponse.statusCode) { throw CueDirectError.unauthorized }
        guard (200..<300).contains(httpResponse.statusCode),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CueDirectError.invalidResponse }
        return object
    }

    private func rpc(_ method: String, credentials: CueDirectCredentials?, body: [String: Any] = [:]) async throws -> [String: Any] {
        try await json(request(method, credentials: credentials, body: body))
    }

    public func exchange(code: String) async throws -> String {
        let response = try await rpc("user.v1.UserAuthPublicService/ExchangeTokenByCode", credentials: nil, body: ["token": code])
        guard let token = response["token"] as? String, !token.isEmpty else { throw CueDirectError.invalidLogin }
        return token
    }

    public func verify(token: String, cookieHeader: String? = nil) async throws -> CueDirectCredentials {
        let unverified = CueDirectCredentials(token: token, userId: "", name: "", cookieHeader: cookieHeader)
        let response = try await rpc("user.v1.UserService/UserInfo", credentials: unverified)
        guard let id = (response["userId"] ?? response["user_id"]) as? String, !id.isEmpty else { throw CueDirectError.invalidLogin }
        let name = (response["displayname"] ?? response["nickname"]) as? String ?? "Cue"
        return CueDirectCredentials(token: token, userId: id, name: name, cookieHeader: cookieHeader)
    }

    public func credits(credentials: CueDirectCredentials) async -> String? {
        guard let response = try? await rpc("user.v1.UserService/GetAvailableCredits", credentials: credentials),
              let value = response["totalCredits"] ?? response["total_credits"] ?? response["refreshCredits"] else { return nil }
        return "Cue credits: \(value)"
    }

    public func agents(credentials: CueDirectCredentials) async throws -> [CueAgent] {
        let response = try await rpc("agents.v1.AgentsService/ListAgentsV2", credentials: credentials,
                                     body: ["agentsOffset": 0, "agentsLimit": 100, "channelsOffset": 0, "channelsLimit": 1])
        let listed = CueDirectProtocol.agents(from: response)
        if !listed.isEmpty { return listed }
        let initialized = try await rpc("agents.v1.AgentsService/InitManusAgent", credentials: credentials)
        if let agent = initialized["agent"] as? [String: Any] {
            return CueDirectProtocol.agents(from: ["agents": [agent]])
        }
        return []
    }

    public func history(credentials: CueDirectCredentials, sessionId: String) async throws -> [CueRemoteMessage] {
        guard let safe = sessionId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { throw CueDirectError.invalidResponse }
        for suffix in ["&layout=events", ""] {
            let response = try await json(request("api/chat/getSessionView?sessionId=\(safe)&type=private\(suffix)", credentials: credentials))
            let parsed = CueDirectProtocol.history(response)
            if !parsed.isEmpty || suffix.isEmpty { return parsed }
        }
        return []
    }

    public func reconcile(credentials: CueDirectCredentials, checkpoint: CueTurnCheckpoint) async throws -> String? {
        CueDirectProtocol.reply(after: checkpoint, in: try await history(credentials: credentials, sessionId: checkpoint.sessionId))
    }

    public func send(credentials: CueDirectCredentials, sessionId: String, text: String,
                     onCheckpoint: @escaping @Sendable (CueTurnCheckpoint) async -> Void,
                     onPartial: @escaping @Sendable (String) async -> Void) async throws -> CueTurnResult {
        var components = URLComponents(string: "wss://api.manus.im/socket.io/")!
        components.queryItems = ["EIO": "4", "transport": "websocket", "locale": "zh-CN",
                                 "tz": TimeZone.current.identifier, "clientType": "web",
                                 "x-product-name": "manus-agents", "branch": "",
                                 "maxSessionSubscriptions": "16", "sessionViewUpdates": "1"].map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw CueDirectError.invalidResponse }
        var headers = URLRequest(url: url)
        headers.setValue(credentials.cookie, forHTTPHeaderField: "Cookie")
        headers.setValue("https://cue.im", forHTTPHeaderField: "Origin")
        headers.setValue(UUID().uuidString, forHTTPHeaderField: "x-client-id")
        let socket = http.webSocketTask(with: headers)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        return try await withTaskCancellationHandler {
            let deadline = Task {
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                socket.cancel(with: .goingAway, reason: nil)
            }
            defer { deadline.cancel() }
            var opened = false
            var connected = false
            var sent = false
            var partial = ""
            let userId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(22).description
            let checkpoint = CueTurnCheckpoint(sessionId: sessionId, userMessageId: userId,
                                               sentAtMs: Date().timeIntervalSince1970 * 1_000)
            var stream = CueStreamAccumulator(sessionId: sessionId, userId: userId)
            do {
                while true {
                    try Task.checkCancellation()
                    let message = try await socket.receive()
                    guard case .string(let frame) = message else { continue }
                    await CueEventLog.shared.record(frame: frame)
                    if frame == "2" { try await socket.send(.string("3")); continue }
                    if !opened {
                        guard frame.hasPrefix("0") else { continue }
                        opened = true
                        let auth = try JSONSerialization.data(withJSONObject: ["token": credentials.token])
                        try await socket.send(.string("40" + String(decoding: auth, as: UTF8.self)))
                        continue
                    }
                    if !connected {
                        if frame.hasPrefix("44") { throw CueDirectError.unauthorized }
                        guard frame.hasPrefix("40") else { continue }
                        connected = true
                        try await socket.send(.string(CueDirectProtocol.packet(type: "join_session", sessionId: sessionId,
                                                          id: UUID().uuidString, timestamp: Date().timeIntervalSince1970 * 1000)))
                        await onCheckpoint(checkpoint)
                        try await socket.send(.string(CueDirectProtocol.packet(type: "user_message", sessionId: sessionId,
                                                          id: userId, timestamp: Date().timeIntervalSince1970 * 1000, content: text)))
                        sent = true
                        continue
                    }
                    if let event = CueDirectProtocol.socketEvent(frame), stream.push(event) {
                        partial = stream.text
                        await onPartial(partial)
                    }
                    if stream.settled { break }
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if !sent { throw error }
            }
            guard sent else { throw CueDirectError.invalidResponse }
            if stream.acknowledged && stream.settled && !stream.failed && !stream.text.isEmpty {
                return CueTurnResult(text: stream.text, sessionId: sessionId, userMessageId: userId, confirmed: true)
            }
            if let remote = try? await history(credentials: credentials, sessionId: sessionId),
               let confirmed = CueDirectProtocol.reply(after: checkpoint, in: remote, outboundText: text) {
                return CueTurnResult(text: confirmed, sessionId: sessionId, userMessageId: userId, confirmed: true)
            }
            if stream.acknowledged && !stream.failed && !stream.text.isEmpty {
                return CueTurnResult(text: stream.text, sessionId: sessionId, userMessageId: userId, confirmed: false)
            }
            throw CueDirectError.interrupted(checkpoint, partial)
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }
}
