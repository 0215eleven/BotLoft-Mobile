import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
    // MARK: - Cue Native Direct

    public var isCueDirectSignedIn: Bool { cueDirectCredentials != nil && !cueDirectAuthExpired }

    public func isCueDirectActive(for bot: SyncedBot) -> Bool {
        bot.platformId == .cue && !bot.isStandaloneWeb
    }

    public func completeCueDirectLogin(_ credentials: CueDirectCredentials) {
        guard KeychainStore.saveCueDirectCredentials(credentials) else {
            cueDirectStatusError = "Cue sign-in could not be saved to the Keychain."
            return
        }
        if cueDirectCredentials?.userId != credentials.userId { cuePendingByBotId.removeAll(); persistCuePending() }
        cueDirectCredentials = credentials
        cueDirectAuthExpired = false
        cueDirectStatusError = nil
    }

    public func signOutCueDirect() {
        for task in cueDirectTasks.values { task.cancel() }
        cueDirectTasks.removeAll()
        for key in cueDirectGeneration.keys { cueDirectGeneration[key, default: 0] &+= 1 }
        cueDirectCredentials = nil
        cueDirectAuthExpired = false
        cueAgents = []
        cueCredits = nil
        cuePendingByBotId.removeAll()
        persistCuePending()
        KeychainStore.clearCueDirectCredentials()
    }

    public func refreshCueAgents() async {
        guard let credentials = cueDirectCredentials else { return }
        do {
            let agents = try await CueDirectClient.shared.agents(credentials: credentials)
            guard cueDirectCredentials?.token == credentials.token else { return }
            cueAgents = agents
            cueCredits = await CueDirectClient.shared.credits(credentials: credentials)
            guard cueDirectCredentials?.token == credentials.token else { return }
            ensureNativeCueBots()
        } catch {
            cueDirectStatusError = error.localizedDescription
            if case CueDirectError.unauthorized = error { cueDirectAuthExpired = true }
        }
    }

     func ensureNativeCueBots() {
        guard let credentials = cueDirectCredentials else { return }
        let groupId: String
        if let first = snapshot.groups.first { groupId = first.id }
        else { groupId = SyncedGroup.standaloneDefault.id; snapshot.groups.append(.standaloneDefault) }
        let accountId = "acc_ios_cue_direct"
        snapshot.accounts[accountId] = SyncedAccount(id: accountId, platformId: .cue,
                                                       displayName: credentials.name, handle: "cue.im", status: .online)
        for agent in cueAgents {
            let id = "bot_ios_cue_\(agent.id)"
            if let idx = snapshot.bots.firstIndex(where: { $0.id == id }) {
                snapshot.bots[idx].activeSessionId = agent.sessionId
                unhideBot(botId: id)
            } else {
                let bot = SyncedBot(id: id, platformId: .cue, name: agent.name,
                                    groupId: groupId, activeAccountId: accountId, activeSessionId: agent.sessionId)
                snapshot.bots.insert(bot, at: 0)
                snapshot.messages[id] = []
            }
        }
        scheduleCacheSave()
    }

    public func refreshCueHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isCueDirectActive(for: bot), isCueDirectSignedIn,
              let credentials = cueDirectCredentials, let sessionId = bot.activeSessionId else { return }
        if !force && cueDirectTasks[bot.id] != nil { return }
        let generation = cueDirectGeneration[bot.id] ?? 0
        do {
            let remote = try await CueDirectClient.shared.history(credentials: credentials, sessionId: sessionId)
            guard cueDirectGeneration[bot.id, default: 0] == generation,
                  cueDirectCredentials?.token == credentials.token else { return }
            let pending = cuePendingByBotId[bot.id]
            if let pending {
                guard pending.checkpoint.sessionId == sessionId else { return }
                guard CueDirectProtocol.reply(after: pending.checkpoint, in: remote) != nil else {
                    cueDirectStatusError = "Cue has not confirmed this reply. Refresh later; do not resend the turn."
                    return
                }
            }
            if !remote.isEmpty {
                let existing = snapshot.messages[bot.id] ?? []
                let serverMessages = remote.map {
                    SyncedMessage(id: $0.id, botId: bot.id, accountId: bot.activeAccountId,
                                  role: $0.role, text: $0.text, createdAt: $0.timestamp)
                }
                let remoteIds = Set(serverMessages.map(\.id))
                snapshot.messages[bot.id] = (serverMessages + existing.filter {
                    !remoteIds.contains($0.id) && $0.id != pending?.replyMessageId && $0.id != pending?.userMessageId
                }).sorted { $0.createdAt < $1.createdAt }
            }
            cueDirectStatusError = nil
            flushCacheToDisk()
            if pending != nil {
                cuePendingByBotId.removeValue(forKey: bot.id)
                persistCuePending()
            }
        } catch {
            if case CueDirectError.unauthorized = error { cueDirectAuthExpired = true }
            cueDirectStatusError = error.localizedDescription
        }
    }

     func sendDirectCueMessage(to bot: SyncedBot, text: String,
                                      attachments: [MobileOutboundAttachment], optimisticUserMsg: SyncedMessage) async {
        guard let credentials = cueDirectCredentials, let sessionId = bot.activeSessionId, isCueDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: "Sign in to Cue first.")
            return
        }
        guard attachments.isEmpty else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: "Cue attachments are not yet supported.")
            return
        }
        guard cuePendingByBotId[bot.id] == nil, cueDirectTasks[bot.id] == nil else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: "Resolve the previous Cue turn before sending another.")
            return
        }
        let botId = bot.id
        let replyId = "ios_cue_reply_\(UUID().uuidString.lowercased())"
        cueDirectGeneration[botId, default: 0] &+= 1
        let generation = cueDirectGeneration[botId]!
        appendOrUpdateMessage(botId: botId, message: optimisticUserMsg)
        typingByBotId[botId] = true
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await CueDirectClient.shared.send(credentials: credentials, sessionId: sessionId, text: text) { checkpoint in
                    await MainActor.run {
                        guard self.cueDirectGeneration[botId] == generation else { return }
                        self.cuePendingByBotId[botId] = CuePending(checkpoint: checkpoint,
                            userMessageId: optimisticUserMsg.id, replyMessageId: replyId)
                        self.persistCuePending()
                        self.flushCacheToDisk()
                    }
                } onPartial: { partial in
                    await MainActor.run {
                        guard self.cueDirectGeneration[botId] == generation else { return }
                        self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(id: replyId,
                            botId: botId, accountId: bot.activeAccountId, role: "bot", text: partial,
                            createdAt: Date().timeIntervalSince1970 * 1000))
                    }
                }
                guard self.cueDirectGeneration[botId] == generation else { return }
                self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(id: replyId,
                    botId: botId, accountId: bot.activeAccountId, role: "bot", text: result.text,
                    createdAt: Date().timeIntervalSince1970 * 1000))
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                self.cueDirectStatusError = nil
                await self.refreshCueHistory(for: bot, force: true)
            } catch CueDirectError.interrupted(_, let partial) {
                guard self.cueDirectGeneration[botId] == generation else { return }
                self.cueDirectStatusError = "Cue stream interrupted; refresh to check the original turn."
                if !partial.isEmpty {
                    self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(id: replyId,
                        botId: botId, accountId: bot.activeAccountId, role: "bot", text: partial,
                        createdAt: Date().timeIntervalSince1970 * 1000))
                }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id,
                                         delivery: "sent", error: self.cueDirectStatusError)
            } catch is CancellationError {
                return
            } catch {
                guard self.cueDirectGeneration[botId] == generation else { return }
                self.cueDirectStatusError = error.localizedDescription
                if case CueDirectError.unauthorized = error { self.cueDirectAuthExpired = true }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id,
                    delivery: self.cuePendingByBotId[botId] == nil ? "failed" : "sent", error: error.localizedDescription)
            }
            guard self.cueDirectGeneration[botId] == generation else { return }
            self.typingByBotId[botId] = false
            self.cueDirectTasks.removeValue(forKey: botId)
            self.flushCacheToDisk()
        }
        cueDirectTasks[botId] = task
    }

}
