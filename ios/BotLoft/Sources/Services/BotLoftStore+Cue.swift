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
        if var account = snapshot.accounts["acc_ios_cue_direct"] {
            account.status = .online
            snapshot.accounts[account.id] = account
            scheduleCacheSave()
        }
    }

    public func signOutCueDirect() {
        for task in cueDirectTasks.values { task.cancel() }
        cueDirectTasks.removeAll()
        for botId in cueDirectGeneration.keys { pendingDeltas.removeValue(forKey: botId) }
        for task in cueReconcileTasks.values { task.cancel() }
        cueReconcileTasks.removeAll()
        for key in cueDirectGeneration.keys { cueDirectGeneration[key, default: 0] &+= 1 }
        cueDirectCredentials = nil
        cueDirectAuthExpired = false
        cueDirectStatusError = nil
        cueAgents = []
        cueCreditsRefreshGeneration &+= 1
        cueCreditsLoading = false
        cueCredits = nil
        if var account = snapshot.accounts["acc_ios_cue_direct"] {
            account.status = .offline
            snapshot.accounts[account.id] = account
            scheduleCacheSave()
        }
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
            await refreshCueCredits()
            guard cueDirectCredentials?.token == credentials.token else { return }
            ensureNativeCueBots()
        } catch {
            cueDirectStatusError = error.localizedDescription
            if case CueDirectError.unauthorized = error { cueDirectAuthExpired = true }
        }
    }

    public func refreshCueCredits() async {
        guard let credentials = cueDirectCredentials, isCueDirectSignedIn else { return }
        cueCreditsRefreshGeneration &+= 1
        let generation = cueCreditsRefreshGeneration
        cueCreditsLoading = true
        let credits = await CueDirectClient.shared.credits(credentials: credentials)
        guard cueCreditsRefreshGeneration == generation,
              cueDirectCredentials?.token == credentials.token,
              isCueDirectSignedIn else { return }
        cueCredits = credits
        cueCreditsLoading = false
    }

    public static let nativeCueBotId = "bot_ios_cue_direct"

    public var selectedCueAgent: CueAgent? {
        let session = snapshot.bots.first(where: { $0.id == Self.nativeCueBotId })?.activeSessionId
        return cueAgents.first(where: { $0.sessionId == session }) ??
            cueAgents.first(where: \.isManus) ?? cueAgents.first
    }

    public func selectCueAgent(_ agent: CueAgent) {
        guard cueAgents.contains(agent), cuePendingByBotId[Self.nativeCueBotId] == nil,
              cueDirectTasks[Self.nativeCueBotId] == nil,
              let index = snapshot.bots.firstIndex(where: { $0.id == Self.nativeCueBotId }) else { return }
        snapshot.bots[index].activeSessionId = agent.sessionId
        cueDirectStatusError = nil
        scheduleCacheSave()
    }

    func ensureNativeCueBots() {
        guard let credentials = cueDirectCredentials else { return }
        let accountId = "acc_ios_cue_direct"
        let legacyBots = snapshot.bots.filter { bot in
            bot.platformId == .cue && !bot.isStandaloneWeb && bot.activeAccountId == accountId &&
                bot.id.hasPrefix("bot_ios_cue_") && bot.id != Self.nativeCueBotId
        }
        let primaryAgent = cueAgents.first(where: \.isManus) ?? cueAgents.first
        let session = primaryAgent?.sessionId ?? legacyBots.first(where: { $0.name == "Cue" })?.activeSessionId ?? legacyBots.first?.activeSessionId
        guard session != nil || snapshot.bots.contains(where: { $0.id == Self.nativeCueBotId }) else { return }
        let groupId: String
        if let first = snapshot.groups.first { groupId = first.id }
        else { groupId = SyncedGroup.standaloneDefault.id; snapshot.groups.append(.standaloneDefault) }
        snapshot.accounts[accountId] = SyncedAccount(id: accountId, platformId: .cue,
                                                       displayName: credentials.name, handle: "cue.im",
                                                       status: isCueDirectSignedIn ? .online : .offline)
        if let index = snapshot.bots.firstIndex(where: { $0.id == Self.nativeCueBotId }) {
            let selected = snapshot.bots[index].activeSessionId
            if selected == nil || (!cueAgents.isEmpty && !cueAgents.contains(where: { $0.sessionId == selected })) {
                snapshot.bots[index].activeSessionId = session
            }
            snapshot.bots[index].name = "Cue"
        } else {
            let selected = legacyBots.first(where: { cuePendingByBotId[$0.id] != nil })?.activeSessionId ?? session
            snapshot.bots.insert(SyncedBot(id: Self.nativeCueBotId, platformId: .cue, name: "Cue",
                                           groupId: groupId, activeAccountId: accountId,
                                           activeSessionId: selected), at: 0)
        }
        let mainId = Self.nativeCueBotId
        for legacy in legacyBots {
            // Convert disk-backed media before dropping its old conversation directory.
            var merged = snapshot.messages[mainId] ?? []
            var canRemove = true
            for message in snapshot.messages[legacy.id] ?? [] {
                var media: [SyncedMediaPart] = []
                for part in message.media ?? [] {
                    if WorkspaceDiskStore.isMediaReference(part.path) {
                        guard let dataURL = Self.storedMediaDataURL(reference: part.path, botId: legacy.id) else {
                            canRemove = false
                            break
                        }
                        media.append(SyncedMediaPart(kind: part.kind, path: dataURL,
                                                     name: part.name, mimeType: part.mimeType))
                    } else { media.append(part) }
                }
                if !canRemove { break }
                let id = merged.contains(where: { $0.id == message.id }) ? "\(legacy.id)_\(message.id)" : message.id
                merged.append(SyncedMessage(id: id, botId: mainId, accountId: accountId,
                                            role: message.role, text: message.text,
                                            createdAt: message.createdAt, delivery: message.delivery,
                                            error: message.error, tools: message.tools, media: media))
            }
            guard canRemove else { hideBot(botId: legacy.id); continue }
            snapshot.messages[mainId] = merged.sorted { $0.createdAt < $1.createdAt }
            if let pending = cuePendingByBotId.removeValue(forKey: legacy.id) {
                if cuePendingByBotId[mainId] == nil { cuePendingByBotId[mainId] = pending }
            }
            cueDirectGeneration[legacy.id, default: 0] &+= 1
            cueDirectTasks.removeValue(forKey: legacy.id)?.cancel()
            cueReconcileTasks.removeValue(forKey: legacy.id)?.cancel()
            snapshot.messages.removeValue(forKey: legacy.id)
            snapshot.bots.removeAll { $0.id == legacy.id }
            if snapshot.selectedBotId == legacy.id { snapshot.selectedBotId = mainId }
            for roomIndex in (snapshot.rooms ?? []).indices {
                let room = snapshot.rooms![roomIndex]
                var seen = Set<String>()
                let members = room.members.map { member in
                    guard member.botId == legacy.id else { return member }
                    return SyncedRoomMember(botId: mainId, name: "Cue", platformId: PlatformId.cue.rawValue,
                                            role: member.role, state: "idle")
                }.filter { seen.insert($0.botId).inserted }
                let tasks = room.tasks.map { task in
                    guard task.assigneeBotId == legacy.id else { return task }
                    return SyncedRoomTask(id: task.id, assigneeBotId: mainId, assigneeName: "Cue",
                                          prompt: task.prompt, assignedBy: task.assignedBy,
                                          state: task.state, updatedAt: task.updatedAt)
                }
                let messages = room.messages.map { message in
                    guard message.authorBotId == legacy.id else { return message }
                    return SyncedRoomMessage(id: message.id, author: message.author,
                        authorBotId: mainId, text: message.text, createdAt: message.createdAt,
                        notice: message.notice, final: message.final,
                        handoffBotIds: message.handoffBotIds, media: message.media,
                        delivery: message.delivery, error: message.error)
                }
                snapshot.rooms![roomIndex] = SyncedRoom(id: room.id, title: room.title, pinned: room.pinned,
                    mode: room.mode, coordinatorId: room.coordinatorId == legacy.id ? mainId : room.coordinatorId,
                    goal: room.goal, isFinal: room.isFinal, running: room.running,
                    speaker: room.speaker, turn: room.turn, turnLimit: room.turnLimit,
                    error: room.error, taskCounts: room.taskCounts, members: members, tasks: tasks,
                    messages: messages, liveReply: room.liveReply, workingMemory: room.workingMemory,
                    updatedAtMs: room.updatedAtMs)
                var sessionMap = localRoomSessionMap[room.id] ?? [:]
                if let oldSession = sessionMap.removeValue(forKey: legacy.id) {
                    if sessionMap[mainId] == nil { sessionMap[mainId] = oldSession }
                    localRoomSessionMap[room.id] = sessionMap
                    persistLocalRoomSessionMap()
                }
            }
        }
        if let pending = cuePendingByBotId[mainId],
           let index = snapshot.bots.firstIndex(where: { $0.id == mainId }) {
            snapshot.bots[index].activeSessionId = pending.checkpoint.sessionId
            persistCuePending()
            scheduleCueReconciliation(botId: mainId)
        }
        unhideBot(botId: mainId)
        flushCacheToDisk()
    }

    public func clearLocalCueHistory(for bot: SyncedBot) {
        guard isCueDirectActive(for: bot) else { return }
        cueDirectGeneration[bot.id, default: 0] &+= 1
        cueDirectTasks.removeValue(forKey: bot.id)?.cancel()
        pendingDeltas.removeValue(forKey: bot.id)
        cueReconcileTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        cuePendingByBotId.removeValue(forKey: bot.id)
        persistCuePending()
        let cutoff = Date().timeIntervalSince1970 * 1_000
        if let userId = cueDirectCredentials?.userId {
            cueLocalClearBySession["\(userId)|*"] = cutoff
        }
        for session in Set(cueAgents.map(\.sessionId) + [bot.activeSessionId].compactMap { $0 }) {
            cueLocalClearBySession["\(cueDirectCredentials?.userId ?? "")|\(session)"] = cutoff
        }
        UserDefaults.standard.set(cueLocalClearBySession, forKey: Self.cueLocalClearKey)
        snapshot.messages[bot.id] = []
        cueDirectStatusError = nil
        flushCacheToDisk()
    }

    public func visibleCueHistory(_ remote: [CueRemoteMessage], sessionId: String) -> [CueRemoteMessage] {
        let userId = cueDirectCredentials?.userId ?? ""
        let cutoff = max(cueLocalClearBySession["\(userId)|*"] ?? 0,
                         cueLocalClearBySession["\(userId)|\(sessionId)"] ?? 0)
        return remote.filter { $0.timestamp >= cutoff }
    }

    public func refreshCueHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isCueDirectActive(for: bot), isCueDirectSignedIn,
              let credentials = cueDirectCredentials, let sessionId = bot.activeSessionId else { return }
        if !force && cueDirectTasks[bot.id] != nil { return }
        let generation = cueDirectGeneration[bot.id] ?? 0
        do {
            let remote = visibleCueHistory(try await CueDirectClient.shared.history(
                credentials: credentials, sessionId: sessionId), sessionId: sessionId)
            guard cueDirectGeneration[bot.id, default: 0] == generation,
                  cueDirectCredentials?.token == credentials.token else { return }
            let pending = cuePendingByBotId[bot.id]
            if let pending {
                guard pending.checkpoint.sessionId == sessionId else { return }
                let outboundText = snapshot.messages[bot.id]?.first(where: { $0.id == pending.userMessageId })?.text
                guard CueDirectProtocol.reply(after: pending.checkpoint, in: remote, outboundText: outboundText) != nil else {
                    cueDirectStatusError = "Cue reply is not in history yet. You can check again or ignore and continue."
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
            if let pending {
                markMessageDelivery(botId: bot.id, messageId: pending.userMessageId, delivery: "sent", error: nil)
                cuePendingByBotId.removeValue(forKey: bot.id)
                persistCuePending()
                cueReconcileTasks.removeValue(forKey: bot.id)?.cancel()
            }
            flushCacheToDisk()
        } catch {
            if case CueDirectError.unauthorized = error { cueDirectAuthExpired = true }
            cueDirectStatusError = error.localizedDescription
        }
    }

    func scheduleCueReconciliation(botId: String) {
        guard cueReconcileTasks[botId] == nil,
              let pending = cuePendingByBotId[botId], cueDirectCredentials != nil else { return }
        let checkpoint = pending.checkpoint
        cueReconcileTasks[botId] = Task { [weak self] in
            for delay in [UInt64(1), 3, 6] {
                do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) }
                catch { break }
                guard let self, !Task.isCancelled,
                      self.cuePendingByBotId[botId]?.checkpoint == checkpoint,
                      let bot = self.snapshot.bots.first(where: { $0.id == botId }) else { break }
                await self.refreshCueHistory(for: bot, force: true)
            }
            if let self, self.cuePendingByBotId[botId]?.checkpoint == checkpoint {
                if !Task.isCancelled {
                    self.cueDirectStatusError = "Cue did not confirm the original turn. Check again or ignore and continue."
                }
                self.cueReconcileTasks.removeValue(forKey: botId)
            }
        }
    }

    public func ignoreUnconfirmedCueTurn(for bot: SyncedBot) {
        guard isCueDirectActive(for: bot),
              let pending = cuePendingByBotId[bot.id],
              pending.checkpoint.sessionId == bot.activeSessionId else { return }
        cueDirectGeneration[bot.id, default: 0] &+= 1
        cueDirectTasks.removeValue(forKey: bot.id)?.cancel()
        flushPendingChatPartial(botId: bot.id)
        typingByBotId[bot.id] = false
        cueReconcileTasks.removeValue(forKey: bot.id)?.cancel()
        cuePendingByBotId.removeValue(forKey: bot.id)
        persistCuePending()
        markMessageDelivery(botId: bot.id, messageId: pending.userMessageId, delivery: "sent", error: nil)
        markMessageDelivery(botId: bot.id, messageId: pending.replyMessageId, delivery: "failed",
                            error: "The original turn was not confirmed; this reply may be incomplete.")
        cueDirectStatusError = nil
        flushCacheToDisk()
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
        if cuePendingByBotId[bot.id] != nil {
            await refreshCueHistory(for: bot, force: true)
        }
        guard cuePendingByBotId[bot.id] == nil, cueDirectTasks[bot.id] == nil else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: "Check the original Cue turn or choose Ignore and Continue before sending.")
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
                        self.enqueueChatPartial(botId: botId, message: SyncedMessage(id: replyId,
                            botId: botId, accountId: bot.activeAccountId, role: "bot", text: partial,
                            createdAt: Date().timeIntervalSince1970 * 1000))
                    }
                }
                guard self.cueDirectGeneration[botId] == generation else { return }
                self.pendingDeltas.removeValue(forKey: botId)
                self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(id: replyId,
                    botId: botId, accountId: bot.activeAccountId, role: "bot", text: result.text,
                    createdAt: Date().timeIntervalSince1970 * 1000))
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                if result.confirmed {
                    self.cuePendingByBotId.removeValue(forKey: botId)
                    self.persistCuePending()
                    self.cueDirectStatusError = nil
                } else {
                    self.cueDirectStatusError = "Cue reply shown; checking the original turn in the background."
                    self.scheduleCueReconciliation(botId: botId)
                }
            } catch CueDirectError.interrupted(_, let partial) {
                guard self.cueDirectGeneration[botId] == generation else { return }
                self.cueDirectStatusError = "Cue reply not confirmed yet; checking the original turn."
                if !partial.isEmpty {
                    self.pendingDeltas.removeValue(forKey: botId)
                    self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(id: replyId,
                        botId: botId, accountId: bot.activeAccountId, role: "bot", text: partial,
                        createdAt: Date().timeIntervalSince1970 * 1000))
                }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id,
                                         delivery: "sent", error: nil)
                self.scheduleCueReconciliation(botId: botId)
            } catch is CancellationError {
                if self.cueDirectGeneration[botId] == generation {
                    self.flushPendingChatPartial(botId: botId)
                    self.scheduleCueReconciliation(botId: botId)
                }
            } catch {
                guard self.cueDirectGeneration[botId] == generation else { return }
                self.flushPendingChatPartial(botId: botId)
                self.cueDirectStatusError = error.localizedDescription
                if case CueDirectError.unauthorized = error { self.cueDirectAuthExpired = true }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id,
                    delivery: self.cuePendingByBotId[botId] == nil ? "failed" : "sent", error: error.localizedDescription)
                if self.cuePendingByBotId[botId] != nil { self.scheduleCueReconciliation(botId: botId) }
            }
            guard self.cueDirectGeneration[botId] == generation else { return }
            self.typingByBotId[botId] = false
            self.cueDirectTasks.removeValue(forKey: botId)
            self.flushCacheToDisk()
        }
        cueDirectTasks[botId] = task
    }

}
