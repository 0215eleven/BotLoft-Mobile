import XCTest
@testable import BotLoft

final class DecisionInboxTests: XCTestCase {
    private func sample() -> WorkspaceSnapshot {
        var snapshot = WorkspaceSnapshot.empty
        snapshot.bots = [SyncedBot(id: "cue", platformId: .cue, name: "Cue", groupId: "group", activeAccountId: "a"),
                         SyncedBot(id: "dot", platformId: .dot, name: "Dot", groupId: "group", activeAccountId: "b")]
        snapshot.messages["cue"] = [SyncedMessage(id: "failed", botId: "cue", accountId: "a", role: "user", text: "hello",
                                                 createdAt: 100, delivery: "failed", error: "offline")]
        snapshot.rooms = [SyncedRoom(id: "room_ios_test", title: "群聊", members: [SyncedRoomMember(botId: "cue", name: "Cue", platformId: PlatformId.cue.rawValue)],
            messages: [SyncedRoomMessage(id: "reply", author: "Cue", authorBotId: "cue", text: "partial", createdAt: 200,
                                         delivery: "failed", error: "disconnected")])]
        return snapshot
    }

    func testCollectsFailuresLoginAndGroupChatRetry() {
        let items = DecisionInboxModel.items(snapshot: sample(), cuePending: [:], dotPending: [:], expired: [.dot], now: 500)
        XCTAssertEqual(items.count, 3)
        XCTAssertTrue(items.contains(where: { if case .login(.dot) = $0.kind { return true }; return false }))
        XCTAssertTrue(items.contains(where: { if case .chat(botId: "cue", messageId: "failed", canResend: true) = $0.kind { return true }; return false }))
        XCTAssertTrue(items.contains(where: { if case .room(roomId: "room_ios_test", botId: "cue", canRetry: true) = $0.kind { return true }; return false }))
    }

    func testPendingReceiptReplacesRetryWithoutResending() {
        let items = DecisionInboxModel.items(snapshot: sample(), cuePending: ["cue": "user-receipt"], dotPending: [:], expired: [], now: 500)
        XCTAssertFalse(items.contains(where: { if case .chat = $0.kind { return true }; return false }))
        XCTAssertTrue(items.contains(where: {
            if case .unconfirmed(botId: "cue") = $0.kind { return $0.id.contains("user-receipt") }
            return false
        }))
        XCTAssertFalse(items.filter { if case .unconfirmed = $0.kind { return true }; return false }.contains(where: \.canRetry))
    }

    func testStaleSendingIsNotAutomaticallyRetried() {
        var snapshot = sample()
        snapshot.messages["cue"] = [SyncedMessage(id: "stale", botId: "cue", accountId: "a", role: "bot", text: "part",
                                                 createdAt: 1, delivery: "sending")]
        let active = DecisionInboxModel.items(snapshot: snapshot, cuePending: [:], dotPending: [:], expired: [], activeBots: ["cue"], now: 200_000)
        XCTAssertFalse(active.contains(where: { if case .chat = $0.kind { return true }; return false }))
        let inactive = DecisionInboxModel.items(snapshot: snapshot, cuePending: [:], dotPending: [:], expired: [], now: 200_000)
        XCTAssertTrue(inactive.contains(where: { if case .chat = $0.kind { return true }; return false }))
        XCTAssertFalse(inactive.contains(where: { if case .chat = $0.kind { return $0.canRetry }; return false }))
    }

    func testFailedAttachmentCannotBeRetriedWithoutItsContents() {
        var snapshot = sample()
        snapshot.messages["cue"]?[0].media = [SyncedMediaPart(kind: "image", path: "data:image/png;base64,AAAA")]
        let items = DecisionInboxModel.items(snapshot: snapshot, cuePending: [:], dotPending: [:], expired: [], now: 500)
        XCTAssertFalse(items.contains(where: { if case .chat(_, _, let retry) = $0.kind { return retry }; return false }))
    }
}
