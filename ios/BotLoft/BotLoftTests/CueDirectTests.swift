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

final class CueSettingsTests: XCTestCase {
    func testAddAgentCueGoesDirectlyToNativeLogin() {
        XCTAssertTrue(PlatformId.pickerOrder.contains(.cue))
        XCTAssertEqual(PlatformPickDestination.destination(for: .cue), .cueDirect)
        XCTAssertEqual(PlatformPickDestination.destination(for: .dot), .connectionChoice)
        XCTAssertEqual(PlatformPickDestination.destination(for: .grok), .web)
    }

    @MainActor
    func testCueSignOutClearsKeychainAndLeavesNativeBotOffline() throws {
        let store = BotLoftStore()
        store.finishLoadingWorkspace(nil)
        defer { store.signOutCueDirect() }
        let credentials = CueDirectCredentials(token: "local-test-token", userId: "local-test-user", name: "Test Cue")
        XCTAssertTrue(KeychainStore.saveCueDirectCredentials(credentials))
        store.cueDirectCredentials = credentials
        let bot = SyncedBot(id: "bot_ios_cue_test", platformId: .cue, name: "Cue",
                            groupId: "grp", activeAccountId: "acc_ios_cue_direct")
        store.snapshot.bots = [bot]
        store.snapshot.accounts[bot.activeAccountId] = SyncedAccount(
            id: bot.activeAccountId, platformId: .cue, displayName: "Cue", handle: "cue.im", status: .online
        )
        store.cueCredits = "Cue credits: 12"
        store.cueDirectStatusError = "old error"
        XCTAssertEqual(store.status(for: bot), .online)
        store.signOutCueDirect()
        XCTAssertNil(KeychainStore.loadCueDirectCredentials())
        XCTAssertNil(store.cueDirectCredentials)
        XCTAssertNil(store.cueCredits)
        XCTAssertNil(store.cueDirectStatusError)
        XCTAssertEqual(store.status(for: bot), .offline)
        XCTAssertEqual(store.snapshot.accounts[bot.activeAccountId]?.status, .offline)
        XCTAssertTrue(store.snapshot.bots.contains(where: { $0.id == bot.id }))
        store.completeCueDirectLogin(credentials)
        XCTAssertTrue(store.isCueDirectSignedIn)
        XCTAssertEqual(store.snapshot.accounts[bot.activeAccountId]?.status, .online)
    }
}

final class CueStabilityProtocolTests: XCTestCase {
    func testUpstreamSocketFramesSettleAfterAcknowledgedAssistantReply() throws {
        let ack = #"42["message",{"type":"event","sessionId":"s1","event":{"type":"chat","id":"u1","sender":"user","timestamp":2000,"content":"你好"}}]"#
        let delta = #"42["message",{"type":"event","sessionId":"s1","event":{"type":"chatDelta","id":"d1","targetEventId":"a1","sender":"assistant","delta":{"content":"你好，Eleven"},"timestamp":2100}}]"#
        let stop = #"42["message",{"type":"event","sessionId":"s1","event":{"type":"statusUpdate","agentStatus":"stopped","timestamp":2300}}]"#
        var stream = CueStreamAccumulator(sessionId: "s1", userId: "u1")
        XCTAssertFalse(stream.push(try XCTUnwrap(CueDirectProtocol.socketEvent(ack))))
        XCTAssertTrue(stream.push(try XCTUnwrap(CueDirectProtocol.socketEvent(delta))))
        XCTAssertEqual(stream.text, "你好，Eleven")
        XCTAssertFalse(stream.push(try XCTUnwrap(CueDirectProtocol.socketEvent(stop))))
        XCTAssertTrue(stream.acknowledged)
        XCTAssertTrue(stream.settled)
        XCTAssertFalse(stream.failed)
    }

    func testSnapshotAndErrorAreNotAcceptedAsSuccessfulFinish() throws {
        var stream = CueStreamAccumulator(sessionId: "s1", userId: "u1")
        _ = stream.push(["type": "event", "sessionId": "s1", "event": ["type": "chat", "id": "u1", "sender": "user", "timestamp": 2000]])
        _ = stream.push(["type": "event", "sessionId": "s1", "event": ["type": "statusUpdate", "agentStatus": "stopped", "fromSnapshot": true, "timestamp": 2100]])
        XCTAssertFalse(stream.settled)
        _ = stream.push(["type": "event", "sessionId": "s1", "event": ["type": "chat", "id": "a1", "sender": "assistant", "content": "partial", "timestamp": 2200]])
        _ = stream.push(["type": "event", "sessionId": "s1", "event": ["type": "statusUpdate", "agentStatus": "error", "timestamp": 2300]])
        XCTAssertTrue(stream.failed)
        XCTAssertTrue(stream.settled)
    }

    func testHistoryCanMatchServerReassignedUserIdByTextAndTimestamp() {
        let history = [
            CueRemoteMessage(id: "old", role: "user", text: "你好", timestamp: 1000),
            CueRemoteMessage(id: "oldReply", role: "bot", text: "old", timestamp: 1100),
            CueRemoteMessage(id: "remote-user", role: "user", text: "你好", timestamp: 3000),
            CueRemoteMessage(id: "a1", role: "bot", text: "你好，Eleven", timestamp: 3100)
        ]
        let checkpoint = CueTurnCheckpoint(sessionId: "s1", userMessageId: "client-u1", sentAtMs: 2900)
        XCTAssertEqual(CueDirectProtocol.reply(after: checkpoint, in: history, outboundText: "你好"), "你好，Eleven")
        XCTAssertNil(CueDirectProtocol.reply(after: checkpoint, in: history, outboundText: "different"))
        XCTAssertNil(CueDirectProtocol.reply(after: .init(sessionId: "s1", userMessageId: "client-u1"), in: history, outboundText: "你好"))
    }

    func testCompletedAssistantChatSettlesAndSnapshotDoesNot() throws {
        var stream = CueStreamAccumulator(sessionId: "s1", userId: "u1")
        let ack = #"42["message",{"type":"event","sessionId":"s1","event":{"type":"chat","id":"u1","sender":"user","timestamp":2000,"content":"你好"}}]"#
        let complete = #"42["message",{"type":"event","sessionId":"s1","event":{"type":"chat","id":"a1","sender":"assistant","timestamp":2100,"content":"你好，Eleven，今天想让我帮你做点什么？","messageStatus":"completed"}}]"#
        _ = stream.push(try XCTUnwrap(CueDirectProtocol.socketEvent(ack)))
        XCTAssertTrue(stream.push(try XCTUnwrap(CueDirectProtocol.socketEvent(complete))))
        XCTAssertEqual(stream.text, "你好，Eleven，今天想让我帮你做点什么？")
        XCTAssertTrue(stream.settled)
        XCTAssertFalse(stream.failed)
    }

    func testHistoryDoesNotMatchOldOrFutureIdenticalUserMessage() {
        let checkpoint = CueTurnCheckpoint(sessionId: "s1", userMessageId: "client", sentAtMs: 30_000)
        let remote = [
            CueRemoteMessage(id: "old", role: "user", text: "你好", timestamp: 1_000),
            CueRemoteMessage(id: "old-a", role: "bot", text: "old answer", timestamp: 1_100),
            CueRemoteMessage(id: "future", role: "user", text: "你好", timestamp: 151_000),
            CueRemoteMessage(id: "future-a", role: "bot", text: "future answer", timestamp: 151_100)
        ]
        XCTAssertNil(CueDirectProtocol.reply(after: checkpoint, in: remote, outboundText: "你好"))
    }

    @MainActor
    func testIgnoreUnconfirmedCueTurnClearsCheckpointAndDoesNotResend() {
        let store = BotLoftStore()
        defer { store.signOutCueDirect() }
        let bot = SyncedBot(id: "cue-ignore-test", platformId: .cue, name: "Cue",
                            groupId: "grp", activeAccountId: "acc_ios_cue_direct", activeSessionId: "session-test")
        let checkpoint = CueTurnCheckpoint(sessionId: "session-test", userMessageId: "sent-u")
        store.snapshot.bots = [bot]
        store.cuePendingByBotId[bot.id] = BotLoftStore.CuePending(
            checkpoint: checkpoint, userMessageId: "local-u", replyMessageId: "local-r")
        store.persistCuePending()
        store.ignoreUnconfirmedCueTurn(for: bot)
        XCTAssertNil(store.cuePendingByBotId[bot.id])
        XCTAssertNil(UserDefaults.standard.data(forKey: BotLoftStore.cuePendingKey).flatMap {
            try? JSONDecoder().decode([String: BotLoftStore.CuePending].self, from: $0)
        }?[bot.id])
    }

    func testOldCheckpointDecodesWithoutTimestamp() throws {
        let old = Data(#"{"sessionId":"s1","userMessageId":"u1"}"#.utf8)
        let checkpoint = try JSONDecoder().decode(CueTurnCheckpoint.self, from: old)
        XCTAssertNil(checkpoint.sentAtMs)
        XCTAssertEqual(checkpoint.userMessageId, "u1")
    }

    func testExportedEventLogContainsNoPayloadOrUnrecognizedSecretStatus() async {
        let log = CueEventLog()
        await log.record(frame: #"42["message",{"type":"event","sessionId":"private-session","token":"SECRET-TOKEN","event":{"type":"statusUpdate","agentStatus":"stopped","cookie":"SECRET-COOKIE","content":"PRIVATE CHAT"}}]"#)
        await log.record(frame: #"42["message",{"type":"event","event":{"type":"SECRET-EVENT","agentStatus":"SECRET-STATUS"}}]"#)
        let exported = await log.export()
        XCTAssertTrue(exported.contains("statusUpdate / stopped"))
        for secret in ["SECRET", "PRIVATE CHAT", "private-session"] { XCTAssertFalse(exported.contains(secret)) }
    }
}

@MainActor
final class CueSingleConversationTests: XCTestCase {
    func testLegacyAgentsBecomeOneCueBotWithoutDiscardingMessagesOrManualWebBot() {
        let store = BotLoftStore()
        let credentials = CueDirectCredentials(token: "test", userId: "test-user", name: "Cue")
        store.cueDirectCredentials = credentials
        store.cueAgents = [
            CueAgent(id: "main", sessionId: "main-session", name: "Cue", isManus: true),
            CueAgent(id: "eek", sessionId: "eek-session", name: "EEk", isManus: false)
        ]
        let main = SyncedBot(id: "bot_ios_cue_main", platformId: .cue, name: "Cue",
                             groupId: "grp", activeAccountId: "acc_ios_cue_direct", activeSessionId: "main-session")
        let eek = SyncedBot(id: "bot_ios_cue_eek", platformId: .cue, name: "EEk",
                            groupId: "grp", activeAccountId: "acc_ios_cue_direct", activeSessionId: "eek-session")
        let manual = SyncedBot(id: "user-web-cue", platformId: .cue, name: "My Cue Web",
                               groupId: "grp", activeAccountId: "other", standaloneUrl: "https://cue.im")
        store.snapshot.bots = [main, eek, manual]
        store.snapshot.selectedBotId = eek.id
        store.snapshot.messages[eek.id] = [SyncedMessage(id: "eek-answer", botId: eek.id,
            accountId: eek.activeAccountId, role: "bot", text: "Existing EEk reply", createdAt: 2000)]
        store.snapshot.rooms = [SyncedRoom(id: "room_ios_test", title: "Test",
            members: [SyncedRoomMember(botId: main.id, name: main.name, platformId: "cue"),
                      SyncedRoomMember(botId: eek.id, name: eek.name, platformId: "cue")])]
        store.ensureNativeCueBots()
        let native = store.snapshot.bots.filter { $0.platformId == .cue && !$0.isStandaloneWeb }
        XCTAssertEqual(native.map(\.id), [BotLoftStore.nativeCueBotId])
        XCTAssertTrue(store.snapshot.bots.contains(where: { $0.id == manual.id }))
        XCTAssertEqual(store.snapshot.selectedBotId, BotLoftStore.nativeCueBotId)
        XCTAssertEqual(store.snapshot.messages[BotLoftStore.nativeCueBotId]?.map(\.text), ["Existing EEk reply"])
        XCTAssertEqual(store.snapshot.collaborationRooms.first?.members.map(\.botId), [BotLoftStore.nativeCueBotId])
        XCTAssertEqual(store.selectedCueAgent?.id, "main")
    }

    func testSelectingAgentChangesOnlyFutureTargetAndClearStaysLocal() {
        let old = UserDefaults.standard.object(forKey: BotLoftStore.cueLocalClearKey)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: BotLoftStore.cueLocalClearKey) }
            else { UserDefaults.standard.removeObject(forKey: BotLoftStore.cueLocalClearKey) }
        }
        let store = BotLoftStore()
        store.cueDirectCredentials = CueDirectCredentials(token: "test", userId: "cue-test-user", name: "Cue")
        let main = CueAgent(id: "main", sessionId: "main-session", name: "Cue", isManus: true)
        let eek = CueAgent(id: "eek", sessionId: "eek-session", name: "EEk", isManus: false)
        store.cueAgents = [main, eek]
        store.ensureNativeCueBots()
        let bot = store.snapshot.bots.first { $0.id == BotLoftStore.nativeCueBotId }!
        store.snapshot.messages[bot.id] = [SyncedMessage(id: "original", botId: bot.id,
            accountId: bot.activeAccountId, role: "user", text: "Keep until clear", createdAt: 1)]
        store.selectCueAgent(eek)
        XCTAssertEqual(store.selectedCueAgent?.id, "eek")
        XCTAssertEqual(store.snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId, "eek-session")
        XCTAssertEqual(store.snapshot.messages[bot.id]?.first?.text, "Keep until clear")
        store.clearLocalCueHistory(for: bot)
        XCTAssertEqual(store.snapshot.messages[bot.id], [])
        XCTAssertEqual(store.snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId, "eek-session")
        let remote = [CueRemoteMessage(id: "old", role: "bot", text: "Cloud remains", timestamp: 1)]
        XCTAssertTrue(store.visibleCueHistory(remote, sessionId: "main-session").isEmpty)
        XCTAssertTrue(store.visibleCueHistory(remote, sessionId: "eek-session").isEmpty)
    }
}

@MainActor
final class NativeStreamBatchingTests: XCTestCase {
    func testPartialsCoalesceAndFinalMessageWinsPendingFlush() {
        let store = BotLoftStore()
        let botId = "batch-test"
        let initial = SyncedMessage(id: "reply", botId: botId, accountId: "acc", role: "bot", text: "A", createdAt: 1)
        var second = initial
        second.text = "AB"
        var final = initial
        final.text = "ABC"
        store.enqueueChatPartial(botId: botId, message: initial)
        store.enqueueChatPartial(botId: botId, message: second)
        XCTAssertNil(store.snapshot.messages[botId])
        XCTAssertEqual(store.pendingDeltas[botId]?.text, "AB")
        store.appendOrUpdateMessage(botId: botId, message: final)
        store.flushPendingDeltas()
        XCTAssertEqual(store.snapshot.messages[botId]?.map(\.text), ["ABC"])
        XCTAssertNil(store.pendingDeltas[botId])
    }

    func testStopFlushesLastNativePartialWithoutStaleOverwrite() {
        let store = BotLoftStore()
        let bot = SyncedBot(id: "batch-cue", platformId: .cue, name: "Cue", groupId: "grp", activeAccountId: "acc")
        let partial = SyncedMessage(id: "reply", botId: bot.id, accountId: "acc", role: "bot", text: "partial", createdAt: 1)
        store.enqueueChatPartial(botId: bot.id, message: partial)
        store.stopGeneration(for: bot)
        XCTAssertEqual(store.snapshot.messages[bot.id]?.first?.text, "partial")
        store.flushPendingDeltas()
        XCTAssertEqual(store.snapshot.messages[bot.id]?.count, 1)
    }
}
