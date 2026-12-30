// Adapted from ldjx7/multi-agent-account-manager, src-tauri/src/protocol_cue.rs
// (revision 8cc6a75, Apache-2.0). See NOTICE.
import Foundation

public struct CueDirectCredentials: Codable, Sendable {
    public let token: String
    public let userId: String
    public let name: String
    public let cookieHeader: String?
    public init(token: String, userId: String, name: String, cookieHeader: String? = nil) {
        self.token = token
        self.userId = userId
        self.name = name
        self.cookieHeader = cookieHeader
    }
    public var cookie: String { cookieHeader ?? "cue_session_id=\(token); session_id=\(token)" }
}

public struct CueAgent: Sendable, Equatable {
    public let id: String
    public let sessionId: String
    public let name: String
    public let isManus: Bool
}

public struct CueRemoteMessage: Sendable, Equatable {
    public let id: String
    public let role: String
    public let text: String
    public let timestamp: Double
}

public struct CueTurnCheckpoint: Codable, Sendable, Equatable {
    public let sessionId: String
    public let userMessageId: String
    public let sentAtMs: Double?

    public init(sessionId: String, userMessageId: String, sentAtMs: Double? = nil) {
        self.sessionId = sessionId
        self.userMessageId = userMessageId
        self.sentAtMs = sentAtMs
    }
}

public struct CueTurnResult: Sendable {
    public let text: String
    public let sessionId: String
    public let userMessageId: String
    public let confirmed: Bool
}

public enum CueDirectError: LocalizedError {
    case invalidLogin, unauthorized, invalidResponse, noSession, interrupted(CueTurnCheckpoint, String)
    public var errorDescription: String? {
        switch self {
        case .invalidLogin: return "Cue login could not be verified."
        case .unauthorized: return "Cue sign-in expired."
        case .invalidResponse: return "Cue returned an invalid response."
        case .noSession: return "No Cue Agent session is available."
        case .interrupted: return "Cue reply was interrupted; refresh to reconcile the original turn."
        }
    }
}

public enum CueDirectProtocol {
    public static let api = URL(string: "https://api.manus.im")!

    public static func token(inCookieHeader header: String) -> String? {
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2, ["cue_session_id", "session_id"].contains(pair[0].trimmingCharacters(in: .whitespaces).lowercased()),
               !pair[1].trimmingCharacters(in: .whitespaces).isEmpty {
                return pair[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")).removingPercentEncoding
            }
        }
        return nil
    }

    public static func callback(_ url: URL, nonce: String) -> (token: String?, code: String?)? {
        guard ["cue", "cuedev"].contains(url.scheme ?? ""),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let received = parts.queryItems?.first(where: { $0.name == "nonce" })?.value,
              received == nonce else { return nil }
        let items = (parts.queryItems ?? []) + (URLComponents(string: "https://cue.im/?\(parts.fragment ?? "")")?.queryItems ?? [])
        let token = items.first { ["token", "cue_session_id", "session_id"].contains($0.name) }?.value
        let code = items.first { $0.name == "login_code" }?.value
        guard token?.isEmpty == false || code?.isEmpty == false else { return nil }
        return (token, code)
    }

    public static func agents(from json: [String: Any]) -> [CueAgent] {
        var seen = Set<String>()
        return ((json["agents"] as? [[String: Any]]) ?? []).compactMap { item in
            guard let session = (item["sessionUid"] ?? item["session_uid"]) as? String, !session.isEmpty else { return nil }
            let id = (item["uid"] ?? item["agentUid"] ?? item["id"]) as? String ?? session
            guard seen.insert(id).inserted else { return nil }
            let manus = item["isManus"] as? Bool ?? false
            return CueAgent(id: id, sessionId: session,
                            name: (item["name"] ?? item["displayName"]) as? String ?? (manus ? "Manus" : "Cue Agent"), isManus: manus)
        }.sorted { $0.isManus && !$1.isManus }
    }

    public static func socketEvent(_ frame: String) -> [String: Any]? {
        guard frame.hasPrefix("42"), let bracket = frame.firstIndex(of: "["),
              let data = frame[bracket...].data(using: .utf8),
              let values = try? JSONSerialization.jsonObject(with: data) as? [Any],
              values.count >= 2, values[0] as? String == "message" else { return nil }
        return values[1] as? [String: Any]
    }

    public static func packet(type: String, sessionId: String, id: String, timestamp: Double, content: String? = nil) -> String {
        var payload: [String: Any] = ["id": id, "type": type, "sessionId": sessionId, "timestamp": timestamp]
        if type == "join_session" {
            payload["lastMessageId"] = "new_session"
            payload["version"] = 2
        } else {
            payload["agentVersion"] = "agent"
            payload["messageType"] = "text"
            payload["content"] = content ?? ""
        }
        let data = try! JSONSerialization.data(withJSONObject: ["message", payload], options: [.fragmentsAllowed, .sortedKeys])
        return "42" + String(decoding: data, as: UTF8.self)
    }

    public static func history(_ root: Any) -> [CueRemoteMessage] {
        var messages: [String: CueRemoteMessage] = [:]
        func scan(_ value: Any, pending: Bool) {
            if let array = value as? [Any] { array.forEach { scan($0, pending: pending) }; return }
            guard let object = value as? [String: Any] else { return }
            let isPending = pending || object["messageStatus"] as? String == "pending"
            if !isPending, object["type"] as? String == "chat",
               let id = object["id"] as? String, !id.isEmpty,
               let sender = object["sender"] as? String,
               ["assistant", "user"].contains(sender),
               object["noRender"] as? Bool != true, object["userCanceled"] as? Bool != true {
                let pieces = (object["contents"] as? [[String: Any]] ?? []).compactMap { $0["noRender"] as? Bool == true ? nil : ($0["value"] ?? $0["text"]) as? String }
                let text = (object["content"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? pieces.joined(separator: "\n")
                if !text.isEmpty {
                    let item = CueRemoteMessage(id: id, role: sender == "assistant" ? "bot" : "user", text: text,
                                                timestamp: (object["timestamp"] as? NSNumber)?.doubleValue ?? 0)
                    if let previous = messages[id] {
                        if text.count > previous.text.count || item.timestamp > previous.timestamp { messages[id] = item }
                    } else {
                        messages[id] = item
                    }
                }
            }
            for key in ["turns", "events", "event", "blocks", "items", "page", "result", "results"] {
                if let child = object[key] { scan(child, pending: isPending) }
            }
        }
        scan(root, pending: false)
        return messages.values.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
    }

    public static func reply(after checkpoint: CueTurnCheckpoint, in history: [CueRemoteMessage],
                             outboundText: String? = nil) -> String? {
        let position: Int?
        if let exact = history.firstIndex(where: { $0.id == checkpoint.userMessageId && $0.role == "user" }) {
            position = exact
        } else if let sentAt = checkpoint.sentAtMs, let outboundText {
            // Cue's readback may replace the client-generated user id. Only match this turn if
            // both the text and a fresh timestamp identify the same user message in this session.
            position = history.indices.last(where: { index in
                let item = history[index]
                return item.role == "user" && item.text == outboundText &&
                    item.timestamp >= sentAt - 2_000 && item.timestamp <= sentAt + 120_000
            })
        } else {
            position = nil
        }
        guard let position else { return nil }
        for message in history.dropFirst(position + 1) {
            if message.role == "user" { return nil }
            if message.role == "bot" && !message.text.isEmpty { return message.text }
        }
        return nil
    }
}

/// Filters old session events until the server acknowledges the exact client-generated user ID.
public struct CueStreamAccumulator {
    public private(set) var acknowledged = false
    public private(set) var settled = false
    public private(set) var failed = false
    public private(set) var text = ""
    private var streams: [String: String] = [:]
    private var order: [String] = []
    private var seen = Set<String>()
    private var acknowledgementTimestamp: Double?
    private let sessionId: String
    private let userId: String
    public init(sessionId: String, userId: String) { self.sessionId = sessionId; self.userId = userId }

    public mutating func push(_ payload: [String: Any]) -> Bool {
        if let sid = payload["sessionId"] as? String, !sid.isEmpty, sid != sessionId { return false }
        if payload["type"] as? String == "agent_error", acknowledged {
            failed = true
            settled = true
            return false
        }
        guard payload["type"] as? String == "event", let event = payload["event"] as? [String: Any] else { return false }
        if event["type"] as? String == "eventsNotifyEventsAfter" {
            var changed = false
            for item in (event["events"] ?? event["items"]) as? [[String: Any]] ?? [] {
                changed = push(["type": "event", "sessionId": sessionId, "event": item["event"] ?? item]) || changed
            }
            return changed
        }
        let kind = event["type"] as? String ?? ""
        if kind == "chat", event["sender"] as? String == "user" {
            if event["id"] as? String == userId {
                acknowledged = true
                acknowledgementTimestamp = (event["timestamp"] as? NSNumber)?.doubleValue
            }
            return false
        }
        guard acknowledged else { return false }
        if event["fromSnapshot"] as? Bool == true { return false }
        if let timestamp = (event["timestamp"] as? NSNumber)?.doubleValue,
           let ack = acknowledgementTimestamp, timestamp < ack { return false }
        if kind == "statusUpdate" {
            let state = (event["agentStatus"] ?? event["status"]) as? String ?? ""
            if ["running", "thinking", "working", "pending"].contains(state) { settled = false }
            if ["error", "failed"].contains(state) { failed = true; settled = true }
            if ["stopped", "completed", "finished"].contains(state) { settled = true }
            return false
        }
        let sender = event["sender"] as? String ?? (kind == "chatDelta" ? "assistant" : "")
        guard sender == "assistant", event["noRender"] as? Bool != true,
              event["userCanceled"] as? Bool != true else { return false }
        let id = event["id"] as? String ?? ""
        if kind == "chatDelta" {
            if !id.isEmpty && !seen.insert(id).inserted { return false }
            let target = event["targetEventId"] as? String ?? "_default"
            let chunk = (event["delta"] as? [String: Any])?["content"] as? String ?? ""
            guard !chunk.isEmpty else { return false }
            if streams[target] == nil { order.append(target) }
            streams[target, default: ""] += chunk
        } else if kind == "chat" {
            let contents = (event["contents"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }
            let full = event["content"] as? String ?? contents.joined(separator: "\n")
            guard !full.isEmpty else { return false }
            let target = id.isEmpty ? "_default" : id
            if streams[target] == nil { order.append(target) }
            streams[target] = full
        } else { return false }
        text = order.compactMap { streams[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let messageStatus = event["messageStatus"] as? String ?? ""
        settled = kind == "chat" && ["completed", "complete", "finished", "done"].contains(messageStatus)
        return true
    }
}

/// Keeps only recognized event names and status values. Raw payloads, IDs and message text never enter this log.
actor CueEventLog {
    static let shared = CueEventLog()
    private var entries: [String] = []
    private let knownEvents: Set<String> = ["chat", "chatDelta", "statusUpdate", "eventsNotifyEventsAfter"]
    private let knownStatuses: Set<String> = ["running", "thinking", "working", "pending", "waiting", "stopped", "error", "failed", "completed", "complete", "finished", "done"]
    private let formatter = ISO8601DateFormatter()

    func record(frame: String) {
        guard let payload = CueDirectProtocol.socketEvent(frame) else { return }
        let type = payload["type"] as? String ?? ""
        if type == "agent_error" { append(name: "agent_error", status: "error"); return }
        guard type == "event", let event = payload["event"] as? [String: Any] else { return }
        append(event: event)
        if event["type"] as? String == "eventsNotifyEventsAfter" {
            for item in (event["events"] ?? event["items"]) as? [[String: Any]] ?? [] {
                if let nested = (item["event"] ?? item) as? [String: Any] { append(event: nested) }
            }
        }
    }

    private func append(event: [String: Any]) {
        let name = event["type"] as? String ?? ""
        let status = (event["agentStatus"] ?? event["status"] ?? event["messageStatus"]) as? String ?? ""
        append(name: name, status: status)
    }

    private func append(name: String, status: String) {
        let safeName = knownEvents.contains(name) || name == "agent_error" ? name : "other"
        let safeStatus = knownStatuses.contains(status) ? status : "none"
        entries.append("\(formatter.string(from: Date())) \(safeName) / \(safeStatus)")
        if entries.count > 120 { entries.removeFirst(entries.count - 120) }
    }

    func export() -> String {
        (["Cue event names/status only · no tokens, cookies, IDs or message text"] + entries).joined(separator: "\n")
    }
}
