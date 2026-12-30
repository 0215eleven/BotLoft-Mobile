import XCTest
@testable import BotLoft

final class AntigravityRelayTests: XCTestCase {
    func testCredentialsRequireHTTPSAndDoNotEmbedTokenInURL() throws {
        XCTAssertThrowsError(try AntigravityRelayCredentials(baseURL: "http://relay.invalid", token: "secret"))
        XCTAssertThrowsError(try AntigravityRelayCredentials(baseURL: "https://name:password@relay.invalid", token: "secret"))
        XCTAssertThrowsError(try AntigravityRelayCredentials(baseURL: "https://relay.invalid", token: ""))
        XCTAssertThrowsError(try AntigravityRelayCredentials(baseURL: "https://relay.invalid", token: "a\r\nInjected: header"))
        let credentials = try AntigravityRelayCredentials(baseURL: "https://relay.invalid/", token: "secret")
        XCTAssertEqual(try credentials.url("/v1/chat").absoluteString, "https://relay.invalid/v1/chat")
        XCTAssertFalse(try credentials.url("/v1/chat").absoluteString.contains("secret"))
    }

    func testSimulatedSSEFramesSupportCommentsChineseChunksAndCompletion() {
        let simulated = """
        : heartbeat

        event: start
        data: {"id":"t1","conversation_id":"c1"}

        event: delta
        data: {"id":"t1","text":"你好，"}

        event: delta
        data: {"id":"t1","text":"今天想聊什么？"}

        event: done
        data: {"id":"t1","text":"你好，今天想聊什么？"}

        """
        var parser = AntigravitySSEParser()
        let frames = simulated.components(separatedBy: "\n").compactMap { parser.push(line: $0) }
        XCTAssertEqual(frames, [.start(id: "t1", conversationId: "c1"),
                                .delta(id: "t1", text: "你好，"),
                                .delta(id: "t1", text: "今天想聊什么？"),
                                .done(id: "t1", text: "你好，今天想聊什么？")])
    }

    func testSimulatedErrorAndInvalidFramesDoNotAppearAsDone() {
        var parser = AntigravitySSEParser()
        XCTAssertNil(parser.push(line: "event: error"))
        XCTAssertNil(parser.push(line: "data: {\"id\":\"t1\",\"status\":\"cancelled\"}"))
        XCTAssertEqual(parser.push(line: ""), .error(id: "t1", status: "cancelled"))
        XCTAssertNil(parser.push(line: "event: done"))
        XCTAssertNil(parser.push(line: "data: not-json"))
        XCTAssertNil(parser.push(line: ""))
    }

    func testModelsGroupAndUsageDecode() throws {
        let models = try JSONDecoder().decode([AntigravityRelayModel].self, from: Data("""
            [{"id":"gemini-4-neon-high","name":"Gemini Neon High"},
             {"id":"claude-opus-5-5-high","name":"Claude Opus High"}]
            """.utf8))
        XCTAssertEqual(models.map(\.group), ["Gemini", "Claude"])
        XCTAssertEqual(AntigravityRelayModel.defaultId, "gemini-4-neon-high")
        let usage = try JSONDecoder().decode([AntigravityRelayUsage].self, from: Data("""
            [{"category":"Gemini","name":"5 hours","percent":"90%","reset_at":"2027-01-01"},
             {"category":"Claude","name":"Weekly","percent":"75%","reset_at":"2027-01-07"}]
            """.utf8))
        XCTAssertEqual(usage.map(\.percent), ["90%", "75%"])
        XCTAssertEqual(usage[1].resetAt, "2027-01-07")
    }

    @MainActor
    func testNativeRoutingAndNewConversationPreserveOldMessages() throws {
        XCTAssertEqual(PlatformPickDestination.destination(for: .antigravity), .antigravityDirect)
        let store = BotLoftStore()
        store.finishLoadingWorkspace(nil)
        defer { store.signOutAntigravityRelay() }
        let credentials = try AntigravityRelayCredentials(baseURL: "https://relay.invalid", token: "local-test-token")
        XCTAssertTrue(store.completeAntigravityRelaySetup(credentials))
        let old = try XCTUnwrap(store.ensureLocalNativeBot(for: .antigravity))
        let priorSelections = store.antigravityModelSelections
        defer { store.antigravityModelSelections = priorSelections }
        store.antigravityModelSelections = [:]
        store.antigravityModels = try JSONDecoder().decode([AntigravityRelayModel].self,
            from: Data("[{\"id\":\"gemini-4-neon-high\",\"name\":\"Gemini\"},{\"id\":\"claude-opus-5-5-high\",\"name\":\"Claude\"}]".utf8))
        XCTAssertEqual(store.antigravityModel(for: old), "gemini-4-neon-high")
        store.selectAntigravityModel("claude-opus-5-5-high", for: old)
        XCTAssertEqual(store.antigravityModel(for: old), "claude-opus-5-5-high")
        XCTAssertEqual(store.antigravityRoomModel(roomId: "room-1", botId: old.id), "gemini-4-neon-high")
        XCTAssertEqual(store.antigravityModelSelections["chat:\(old.activeSessionId!)"], "claude-opus-5-5-high")
        XCTAssertEqual(store.status(for: old), .online)
        XCTAssertTrue(store.eligibleRoomBots.contains(where: { $0.id == old.id }))
        store.snapshot.messages[old.id] = [SyncedMessage(id: "prior", botId: old.id,
            accountId: old.activeAccountId, role: "bot", text: "Saved reply", createdAt: 1)]
        let fresh = try XCTUnwrap(store.createNewAntigravityConversation(for: old))
        XCTAssertNotEqual(old.activeSessionId, fresh.activeSessionId)
        XCTAssertEqual(store.antigravityModel(for: fresh), "gemini-4-neon-high")
        XCTAssertEqual(store.snapshot.messages[old.id]?.first?.text, "Saved reply")
        XCTAssertEqual(store.snapshot.messages[fresh.id], [])
        store.signOutAntigravityRelay()
        XCTAssertNil(KeychainStore.loadAntigravityRelayCredentials())
        XCTAssertEqual(store.status(for: old), .offline)
        XCTAssertEqual(store.snapshot.messages[old.id]?.first?.text, "Saved reply")
    }
}
