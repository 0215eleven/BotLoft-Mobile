import Foundation

struct DecisionInboxItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case login(PlatformId)
        case unconfirmed(botId: String)
        case chat(botId: String, messageId: String, canResend: Bool)
        case room(roomId: String, botId: String?, canRetry: Bool)
    }

    let id: String
    let title: String
    let detail: String
    let date: Double
    let kind: Kind

    var canRetry: Bool {
        switch kind {
        case .chat(_, _, let canResend): return canResend
        case .room(_, _, let canRetry): return canRetry
        default: return false
        }
    }
}

enum DecisionInboxModel {
    static func items(
        snapshot: WorkspaceSnapshot,
        cuePending: [String: String],
        dotPending: [String: String],
        expired: Set<PlatformId>,
        activeBots: Set<String> = [],
        now: Double = Date().timeIntervalSince1970 * 1_000
    ) -> [DecisionInboxItem] {
        var items: [DecisionInboxItem] = []
        let pendingBots = Set(cuePending.keys).union(dotPending.keys)
        for bot in snapshot.bots where bot.platformId != .metaMuse {
            if let receipt = cuePending[bot.id] ?? dotPending[bot.id] {
                items.append(.init(id: "receipt:\(bot.id):\(receipt)", title: bot.name,
                                   detail: "Previous reply is unconfirmed. Check the original turn; do not resend.",
                                   date: bot.lastActivityAt, kind: .unconfirmed(botId: bot.id)))
            }
            for message in snapshot.messages[bot.id] ?? [] {
                guard !pendingBots.contains(bot.id) else { continue }
                let failed = message.delivery == "failed" || message.delivery == "interrupted"
                let stale = message.delivery == "sending" && !activeBots.contains(bot.id)
                    && now - message.createdAt > 120_000
                guard failed || stale else { continue }
                let canResend = failed && message.isUser && message.media?.isEmpty != false
                    && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !bot.isStandaloneWeb
                items.append(.init(id: "chat:\(bot.id):\(message.id):\(message.delivery ?? ""):\(message.error ?? "")",
                                   title: bot.name, detail: message.error ?? (stale ? "Reply interrupted; check the chat before sending again." : "Message failed."),
                                   date: message.createdAt,
                                   kind: .chat(botId: bot.id, messageId: message.id, canResend: canResend)))
            }
        }
        for room in snapshot.collaborationRooms {
            if let error = room.error, !error.isEmpty {
                items.append(.init(id: "room:\(room.id):error:\(error)", title: room.title,
                                   detail: error, date: room.updatedAtMs,
                                   kind: .room(roomId: room.id, botId: nil, canRetry: false)))
            }
            for message in room.messages where message.delivery == "failed" || message.delivery == "interrupted" {
                let botId = message.authorBotId
                let canRetry = message.delivery == "failed" && room.isLocalRoom && !room.running
                    && botId != nil && room.members.contains(where: { $0.botId == botId && $0.platform != .metaMuse })
                items.append(.init(id: "room:\(room.id):\(message.id):\(message.delivery ?? ""):\(message.error ?? "")",
                                   title: "\(room.title) · \(message.author)",
                                   detail: message.error ?? "Reply interrupted.", date: message.createdAt ?? room.updatedAtMs,
                                   kind: .room(roomId: room.id, botId: botId, canRetry: canRetry)))
            }
        }
        for platform in expired where platform != .metaMuse {
            guard snapshot.bots.contains(where: { $0.platformId == platform && !$0.isStandaloneWeb }) else { continue }
            items.append(.init(id: "login:\(platform.rawValue)", title: platform.displayName,
                               detail: "Sign-in expired. Sign in again to continue.", date: now,
                               kind: .login(platform)))
        }
        return items.sorted { $0.date > $1.date }
    }
}

extension BotLoftStore {
    var decisionInboxItems: [DecisionInboxItem] {
        DecisionInboxModel.items(
            snapshot: snapshot,
            cuePending: cuePendingByBotId.mapValues { $0.checkpoint.userMessageId }
                .merging(antigravityPendingByBotId.mapValues { $0.turnId }) { first, _ in first },
            dotPending: dotNativePendingByBotId.mapValues { $0.userMessageId },
            expired: Set([
                harkDirectAuthExpired ? PlatformId.hark : nil,
                geminiWebDirectAuthExpired ? .geminiWeb : nil,
                dotDirectAuthExpired ? .dot : nil,
                cueDirectAuthExpired ? .cue : nil,
                antigravityRelayAuthExpired ? .antigravity : nil
            ].compactMap { $0 }),
            activeBots: Set(typingByBotId.filter { $0.value }.map(\.key))
        )
    }

    func reconcileInboxItem(_ item: DecisionInboxItem) async {
        guard case .unconfirmed(let id) = item.kind,
              let bot = snapshot.bots.first(where: { $0.id == id }) else { return }
        switch bot.platformId {
        case .cue: await refreshCueHistory(for: bot, force: true)
        case .antigravity: await reconcileAntigravityTurn(for: bot)
        case .dot: await refreshDotDirectHistory(for: bot, force: true)
        case .hark: await refreshHarkDirectHistory(for: bot, force: true)
        case .geminiWeb: await refreshGeminiWebDirectHistory(for: bot, force: true)
        default: break
        }
    }

    @discardableResult
    func retryInboxItem(_ item: DecisionInboxItem) -> Bool {
        switch item.kind {
        case .chat(let id, let messageId, let canResend) where canResend:
            guard cuePendingByBotId[id] == nil, dotNativePendingByBotId[id] == nil,
                  antigravityPendingByBotId[id] == nil,
                  let bot = snapshot.bots.first(where: { $0.id == id }), !bot.isStandaloneWeb,
                  let message = snapshot.messages[id]?.first(where: { $0.id == messageId && $0.delivery == "failed" && $0.isUser }),
                  message.media?.isEmpty != false, canSend(to: bot) else { return false }
            Task { await sendMessage(to: bot, text: message.text) }
            return true
        case .room(let roomId, let botId?, let canRetry) where canRetry:
            guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
                  room.isLocalRoom, !room.running,
                  room.members.contains(where: { $0.botId == botId && $0.platform != .metaMuse }),
                  room.messages.contains(where: { $0.delivery == "failed" && $0.authorBotId == botId }) else { return false }
            retryRoomMember(roomId: roomId, botId: botId)
            return true
        default: return false
        }
    }
}
