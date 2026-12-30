import XCTest
@testable import BotLoft

final class CueDirectTests: XCTestCase {
    func testCookieAndNonceValidatedCallback() {
        XCTAssertEqual(CueDirectProtocol.token(inCookieHeader: "other=a; cue_session_id=hello%2Fworld; session_id=old"), "hello/world")
        XCTAssertNil(CueDirectProtocol.token(inCookieHeader: "other=a"))
        let url = URL(string: "cue://callback?nonce=expected&login_code=once")!
        XCTAssertEqual(CueDirectProtocol.callback(url, nonce: "expected")?.code, "once")
        XCTAssertNil(CueDirectProtocol.callback(url, nonce: "unexpected"))
        XCTAssertNil(CueDirectProtocol.callback(URL(string: "https://evil.test/?nonce=expected&token=secret")!, nonce: "expected"))
    }

    func testPacketsAndStreamIgnoreSnapshotsUntilMatchingAck() throws {
        let packet = CueDirectProtocol.packet(type: "user_message", sessionId: "s", id: "u", timestamp: 123, content: "Hello")
        let payload = try XCTUnwrap(CueDirectProtocol.socketEvent(packet))
        XCTAssertEqual(payload["id"] as? String, "u")
        XCTAssertEqual(payload["content"] as? String, "Hello")
        XCTAssertNil(CueDirectProtocol.socketEvent("2"))
        var stream = CueStreamAccumulator(sessionId: "s", userId: "u")
        let assistant: [String: Any] = ["type": "event", "sessionId": "s", "event": ["type": "chat", "id": "a", "sender": "assistant", "content": "Answer", "timestamp": 20]]
        XCTAssertFalse(stream.push(assistant))
        XCTAssertFalse(stream.push(["type": "event", "sessionId": "s", "event": ["type": "chat", "id": "other", "sender": "user", "timestamp": 10]]))
        XCTAssertFalse(stream.push(["type": "event", "sessionId": "s", "event": ["type": "chat", "id": "u", "sender": "user", "timestamp": 30]]))
        XCTAssertFalse(stream.push(assistant))
        XCTAssertFalse(stream.push(["type": "event", "sessionId": "elsewhere", "event": ["type": "statusUpdate", "agentStatus": "stopped"]]))
        XCTAssertTrue(stream.push(["type": "event", "sessionId": "s", "event": ["type": "chat", "id": "a2", "sender": "assistant", "content": "Current", "timestamp": 40]]))
        XCTAssertEqual(stream.text, "Current")
        XCTAssertFalse(stream.push(["type": "event", "sessionId": "s", "event": ["type": "chatDelta", "id": "delta", "targetEventId": "a2", "delta": ["content": "!"], "timestamp": 25]]))
        XCTAssertEqual(stream.text, "Current")
        XCTAssertFalse(stream.push(["type": "event", "sessionId": "s", "event": ["type": "statusUpdate", "agentStatus": "stopped", "fromSnapshot": true, "timestamp": 41]]))
        XCTAssertFalse(stream.settled)
        XCTAssertFalse(stream.push(["type": "event", "sessionId": "s", "event": ["type": "statusUpdate", "agentStatus": "stopped", "timestamp": 42]]))
        XCTAssertTrue(stream.settled)
    }

    func testAgentAndExactHistoryReadback() {
        let agents = CueDirectProtocol.agents(from: ["agents": [
            ["uid": "agent-1", "sessionUid": "s1", "name": "Researcher", "isManus": false],
            ["uid": "agent-1", "sessionUid": "duplicate"],
            ["uid": "agent-2", "sessionUid": "s2", "name": "Manus", "isManus": true]
        ]])
        XCTAssertEqual(agents.count, 2)
        XCTAssertEqual(agents.first?.name, "Manus")
        let root: [String: Any] = ["result": ["events": [
            ["type": "chat", "id": "old", "sender": "user", "content": "old", "timestamp": 1],
            ["type": "chat", "id": "old-a", "sender": "assistant", "content": "old reply", "timestamp": 2],
            ["type": "chat", "id": "u", "sender": "user", "content": "current", "timestamp": 3],
            ["type": "chat", "id": "a", "sender": "assistant", "content": "partial", "timestamp": 4, "messageStatus": "pending"],
            ["type": "chat", "id": "a", "sender": "assistant", "content": "confirmed", "timestamp": 5]
        ]]]
        let history = CueDirectProtocol.history(root)
        XCTAssertEqual(CueDirectProtocol.reply(after: .init(sessionId: "s1", userMessageId: "u"), in: history), "confirmed")
        XCTAssertNil(CueDirectProtocol.reply(after: .init(sessionId: "s1", userMessageId: "missing"), in: history))
    }
}
