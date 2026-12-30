import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
    // MARK: - Direct ChatGPT Dot (Mobile Direct Native Chat)

    public static let localDirectDotBotId = "bot_ios_dot_direct"

    public func completeDotDirectLogin(_ credentials: DotDirectCredentials) {
        var credentials = credentials
        let sameVerifiedAccount: Bool = {
            guard let previous = dotDirectCredentials,
                  let accountId = previous.chatgptAccountId, !accountId.isEmpty,
                  let userId = previous.chatgptUserId, !userId.isEmpty else { return false }
            return credentials.chatgptAccountId == accountId && credentials.chatgptUserId == userId
        }()
        credentials.localLoginId = UUID().uuidString
        // A new sign-in is a different refresh epoch, even if it is the same account.
        let allBotIds = Set(snapshot.bots.map(\.id)).union(dotDirectGeneration.keys)
        for botId in allBotIds { bumpDotDirectGeneration(for: botId) }
        for (botId, task) in dotDirectTasks {
            task.cancel()
            typingByBotId[botId] = false
        }
        dotDirectTasks.removeAll()
        if !sameVerifiedAccount {
            dotNativeThreadByBotId.removeAll()
            dotNativePendingByBotId.removeAll()
            dotDirectActiveDotIdByBotId.removeAll()
        }
        dotDirectCredentials = credentials
        persistDotNativeBindings()
        dotDirectAuthExpired = false
        dotDirectStatusError = nil
        dotQuotaError = nil
        KeychainStore.saveDotDirectCredentials(credentials)
        ensureNativeDotBotIfNeeded(credentials: credentials)
        Task {
            await refreshDotProfiles()
            await refreshDotModels(force: true)
            await refreshDotQuota(force: true)
        }
    }

    public func signOutDotDirect() {
        for (_, task) in dotDirectTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(dotDirectGeneration.keys)
        for botId in allBotIds {
            bumpDotDirectGeneration(for: botId)
        }
        dotDirectTasks.removeAll()
        for botId in allBotIds { pendingDeltas.removeValue(forKey: botId) }
        dotDirectActiveDotIdByBotId.removeAll()
        dotNativeThreadByBotId.removeAll()
        dotNativePendingByBotId.removeAll()
        dotDirectCredentials = nil
        persistDotNativeBindings()
        dotDirectAuthExpired = false
        dotDirectStatusError = nil
        dotProfiles = []
        dotModels = []
        dotQuota = nil
        dotQuotaError = nil
        KeychainStore.clearDotDirectCredentials()
        Task { await DotDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .dot && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

     func ensureNativeDotBotIfNeeded(credentials: DotDirectCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .dot && !$0.isStandaloneWeb }) {
            let accId = snapshot.bots[existingIdx].activeAccountId
            if var acc = snapshot.accounts[accId] {
                acc.displayName = credentials.displayName ?? acc.displayName
                acc.handle = credentials.email ?? acc.handle
                acc.status = .online
                snapshot.accounts[accId] = acc
            }
            unhideBot(botId: snapshot.bots[existingIdx].id)
            saveCacheToDisk()
            return
        }
        let accountId = "acc_ios_dot_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .dot,
            displayName: credentials.displayName ?? "ChatGPT Dot",
            handle: credentials.email ?? "chatgpt.com/dots",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectDotBotId,
            platformId: .dot,
            name: "ChatGPT Dot",
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshDotModels(force: Bool = false) async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        if dotModelsLoading && !force { return }
        dotModelsLoading = true
        defer { dotModelsLoading = false }
        do {
            let fetched = try await DotDirectClient.shared.listModels(credentials: credentials, forceRefresh: force)
            dotModels = fetched
            if !selectedDotModelId.isEmpty && !fetched.isEmpty && !fetched.contains(where: { $0.id == selectedDotModelId }) {
                selectedDotModelId = ""
            }
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            // Keep cached models on transient WS errors.
        }
    }

    public func selectDotModel(id: String) {
        selectedDotModelId = id
    }

    public func refreshDotQuota(force: Bool = false) async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        if dotQuotaLoading && !force { return }
        if !force, let existing = dotQuota, (Date().timeIntervalSince1970 - existing.fetchedAt) < 120 {
            return
        }
        dotQuotaLoading = true
        defer { dotQuotaLoading = false }
        do {
            let fetched = try await DotDirectClient.shared.fetchQuota(credentials: credentials)
            dotQuota = fetched
            dotQuotaError = nil
            if let plan = fetched.planType, !plan.isEmpty,
               var current = dotDirectCredentials, current.planType != plan {
                current.planType = plan
                dotDirectCredentials = current
                KeychainStore.saveDotDirectCredentials(current)
            }
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotQuotaError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            dotQuotaError = error.localizedDescription
        }
    }

    public func refreshDotProfiles() async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        dotProfilesLoading = true
        defer { dotProfilesLoading = false }
        do {
            let list = try await DotDirectClient.shared.listProfiles(credentials: credentials)
            dotProfiles = list
            dotDirectStatusError = nil
            if let primary = DotDirectProtocol.selectDotProfile(from: list) {
                for idx in snapshot.bots.indices where snapshot.bots[idx].platformId == .dot && !snapshot.bots[idx].isStandaloneWeb {
                    if snapshot.bots[idx].activeSessionId == nil || snapshot.bots[idx].activeSessionId?.isEmpty == true {
                        snapshot.bots[idx].activeSessionId = primary.messagingRoomId
                    }
                    if dotDirectActiveDotIdByBotId[snapshot.bots[idx].id] == nil {
                        dotDirectActiveDotIdByBotId[snapshot.bots[idx].id] = primary.id
                    }
                }
            }
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            dotDirectStatusError = error.localizedDescription
        }
    }

    public func switchDotProfile(for bot: SyncedBot, profile: DotDirectProfile) {
        guard isDotDirectActive(for: bot) else { return }
        bumpDotDirectGeneration(for: bot.id)
        dotDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        dotDirectActiveDotIdByBotId[bot.id] = profile.id
        dotNativeThreadByBotId[bot.id] = profile.activeRootThreadId.isEmpty ? nil : profile.activeRootThreadId
        dotNativePendingByBotId.removeValue(forKey: bot.id)
        persistDotNativeBindings()
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = profile.messagingRoomId
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
        let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
        Task {
            await refreshDotDirectHistory(for: updatedBot, force: true)
        }
    }

    public func startNewDotConversation(for bot: SyncedBot) async {
        guard isDotDirectActive(for: bot) else { return }
        pendingDeltas.removeValue(forKey: bot.id)
        bumpDotDirectGeneration(for: bot.id)
        dotDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false

        if !selectedDotModelId.isEmpty {
            dotNativeThreadByBotId.removeValue(forKey: bot.id)
            dotNativePendingByBotId.removeValue(forKey: bot.id)
            persistDotNativeBindings()
            snapshot.messages[bot.id] = []
            scheduleCacheSave()
            return
        }

        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        do {
            let created = try await DotDirectClient.shared.createProfile(
                credentials: credentials,
                displayName: "Dot",
                hasExisting: !dotProfiles.isEmpty
            )
            dotProfiles.insert(created, at: 0)
            dotDirectActiveDotIdByBotId[bot.id] = created.id
            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].activeSessionId = created.messagingRoomId
            }
            snapshot.messages[bot.id] = []
            dotDirectStatusError = nil
            scheduleCacheSave()
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch {
            dotDirectStatusError = error.localizedDescription
        }
    }

    public func refreshDotDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isDotDirectActive(for: bot),
              let credentials = dotDirectCredentials,
              isDotDirectSignedIn else { return }
        if !force && dotDirectTasks[bot.id] != nil { return }

        let gen = dotDirectGeneration[bot.id] ?? 0
        dotDirectHistoryLoadingBotId = bot.id
        defer {
            if dotDirectHistoryLoadingBotId == bot.id {
                dotDirectHistoryLoadingBotId = nil
            }
        }

        do {
            if !selectedDotModelId.isEmpty {
                guard let threadId = dotNativeThreadByBotId[bot.id], !threadId.isEmpty else { return }
                if let pending = dotNativePendingByBotId[bot.id] {
                    guard pending.checkpoint.threadId == threadId,
                          dotDirectTasks[bot.id] == nil else { return }
                    if let recovered = try await DotDirectClient.shared.readNativeTurn(credentials: credentials, checkpoint: pending.checkpoint) {
                        guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
                        var messages = snapshot.messages[bot.id] ?? []
                        if !recovered.text.isEmpty {
                            let prior = messages.first { $0.id == pending.replyMessageId }
                            let terminal = recovered.state == .completed || recovered.state == .interrupted || recovered.state == .failed
                            let text = terminal || recovered.text.count >= (prior?.text.count ?? 0)
                                ? recovered.text : (prior?.text ?? recovered.text)
                            let reply = SyncedMessage(
                                id: terminal && !recovered.messageId.isEmpty ? recovered.messageId : pending.replyMessageId,
                                botId: bot.id, accountId: bot.activeAccountId, role: "bot", text: text,
                                createdAt: prior?.createdAt ?? Date().timeIntervalSince1970 * 1000
                            )
                            messages.removeAll { $0.id == pending.replyMessageId || $0.id == reply.id }
                            messages.append(reply)
                            snapshot.messages[bot.id] = messages
                        }
                        if recovered.state != .completed && recovered.state != .interrupted && recovered.state != .failed {
                            dotDirectStatusError = "Dot is still working; refresh to check the original turn."
                            scheduleCacheSave()
                            return
                        }
                        if recovered.state == .completed && !recovered.done {
                            // Keep the checkpoint even when no partial was saved: the reply may be
                            // temporarily absent from readback.
                            dotDirectStatusError = "Dot finished, but its full reply could not be read back yet. The reply shown may be partial; refresh later."
                            scheduleCacheSave()
                            return
                        }
                        let error: String? = recovered.state == .completed
                            ? (recovered.text.isEmpty ? "Dot completed without a text reply." : nil)
                            : "Dot generation ended: \(recovered.state.rawValue)"
                        markMessageDelivery(botId: bot.id, messageId: pending.userMessageId, delivery: "sent", error: error)
                        dotNativePendingByBotId.removeValue(forKey: bot.id)
                        persistDotNativeBindings()
                        scheduleCacheSave()
                        dotDirectStatusError = error
                        return
                    }
                    guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
                    dotDirectStatusError = "The original Dot turn is not confirmed. Refresh later or explicitly start a new conversation."
                    return
                }
                let nativeMsgs = try await DotDirectClient.shared.readNativeThread(
                    credentials: credentials,
                    threadId: threadId,
                    botId: bot.id,
                    accountId: bot.activeAccountId
                )
                guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
                if !nativeMsgs.isEmpty {
                    snapshot.messages[bot.id] = nativeMsgs
                    scheduleCacheSave()
                }
                dotDirectStatusError = nil
                return
            }

            var roomId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId ?? ""
            if roomId.isEmpty {
                let profiles = try await DotDirectClient.shared.listProfiles(credentials: credentials)
                guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
                dotProfiles = profiles
                if let primary = DotDirectProtocol.selectDotProfile(from: profiles) {
                    roomId = primary.messagingRoomId
                    dotDirectActiveDotIdByBotId[bot.id] = primary.id
                    if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                        snapshot.bots[idx].activeSessionId = roomId
                    }
                }
            }
            guard !roomId.isEmpty else { return }

            let roomMessages = try await DotDirectClient.shared.listRoomMessages(
                credentials: credentials,
                roomId: roomId,
                limit: 32
            )
            guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
            var mapped = DotDirectProtocol.toSyncedMessages(
                roomMessages: roomMessages,
                botId: bot.id,
                accountId: bot.activeAccountId
            )
            for idx in mapped.indices {
                if let media = mapped[idx].media, !media.isEmpty {
                    let resolved = await DotDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: media
                    )
                    mapped[idx].media = resolved
                }
            }
            guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
            if !mapped.isEmpty {
                snapshot.messages[bot.id] = mapped
                if let lastTs = mapped.last?.createdAt,
                   let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                    snapshot.bots[idx].lastActivityAt = max(snapshot.bots[idx].lastActivityAt, lastTs)
                }
                scheduleCacheSave()
            }
            dotDirectStatusError = nil
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            dotDirectStatusError = error.localizedDescription
        }
    }

     func sendDirectDotMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "Dot.Direct.NotSignedIn", defaultValue: "Sign in to ChatGPT Dot to chat directly from this iPhone.")
            )
            return
        }

        if !selectedDotModelId.isEmpty, dotNativePendingByBotId[bot.id] != nil {
            let priorGeneration = dotDirectGeneration[bot.id] ?? 0
            await refreshDotDirectHistory(for: bot, force: false)
            guard dotDirectCredentials?.refreshSessionKey == credentials.refreshSessionKey,
                  (dotDirectGeneration[bot.id] ?? 0) == priorGeneration else { return }
            if dotNativePendingByBotId[bot.id] != nil {
                appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
                markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed",
                    error: "The previous Dot turn is unconfirmed. Refresh it or start a new conversation before sending again.")
                scheduleCacheSave()
                return
            }
        }

        pendingDeltas.removeValue(forKey: bot.id)
        let generation = bumpDotDirectGeneration(for: bot.id)
        dotDirectTasks.removeValue(forKey: bot.id)?.cancel()

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "dot_reply_\(UUID().uuidString.prefix(12))"
        let placeholderReply = SyncedMessage(
            id: replyId,
            botId: bot.id,
            accountId: bot.activeAccountId,
            role: "bot",
            text: "",
            createdAt: Date().timeIntervalSince1970 * 1000,
            tools: [
                SyncedToolCall(id: "\(replyId)_thinking", name: "Thinking", status: "running", summary: nil)
            ]
        )
        appendOrUpdateMessage(botId: bot.id, message: placeholderReply)
        typingByBotId[bot.id] = true
        dotDirectStatusError = nil

        let chosenModelId = selectedDotModelId
        let botId = bot.id
        let accountId = bot.activeAccountId

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if !chosenModelId.isEmpty {
                    // Codex App-Server WS Native Model streaming mode
                    let existingThread = self.dotNativeThreadByBotId[botId]
                    let finalUpdate = try await DotDirectClient.shared.streamNativeTurn(
                        credentials: credentials,
                        text: text,
                        threadId: existingThread,
                        model: chosenModelId,
                        effort: "medium",
                        turnKey: botId,
                        onCheckpoint: { [weak self] checkpoint in
                            await MainActor.run {
                                guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                                self.dotNativeThreadByBotId[botId] = checkpoint.threadId
                                self.dotNativePendingByBotId[botId] = DotPendingNativeTurn(
                                    checkpoint: checkpoint, userMessageId: optimisticUserMsg.id, replyMessageId: replyId
                                )
                                self.persistDotNativeBindings()
                                self.flushCacheToDisk()
                            }
                        }
                    ) { [weak self] partial in
                        await MainActor.run {
                            guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                            let msg = SyncedMessage(
                                id: replyId,
                                botId: botId,
                                accountId: accountId,
                                role: "bot",
                                text: partial.text,
                                createdAt: placeholderReply.createdAt,
                                tools: partial.tools.isEmpty ? nil : partial.tools
                            )
                            self.enqueueChatPartial(botId: botId, message: msg)
                        }
                    }

                    guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                    self.dotNativeThreadByBotId[botId] = finalUpdate.threadId
                    self.dotNativePendingByBotId.removeValue(forKey: botId)
                    self.persistDotNativeBindings()
                    self.pendingDeltas.removeValue(forKey: botId)
                    self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                    let finalMsg = SyncedMessage(
                        id: finalUpdate.messageId.isEmpty ? replyId : finalUpdate.messageId,
                        botId: botId,
                        accountId: accountId,
                        role: "bot",
                        text: finalUpdate.text,
                        createdAt: Date().timeIntervalSince1970 * 1000,
                        tools: finalUpdate.tools.isEmpty ? nil : finalUpdate.tools
                    )
                    if finalMsg.id != replyId {
                        self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                    }
                    self.appendOrUpdateMessage(botId: botId, message: finalMsg)
                    if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                        self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                    }
                    self.typingByBotId[botId] = false
                    self.dotDirectTasks.removeValue(forKey: botId)
                    self.scheduleCacheSave()
                    return
                }

                // Calpico Dot Room mode (Orbit profile + SSE + poll reconcile)
                var targetRoomId = self.snapshot.bots.first(where: { $0.id == botId })?.activeSessionId ?? ""
                var targetDotId = self.dotDirectActiveDotIdByBotId[botId] ?? ""
                if targetRoomId.isEmpty || targetDotId.isEmpty {
                    let profiles = try await DotDirectClient.shared.listProfiles(credentials: credentials)
                    guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                    self.dotProfiles = profiles
                    let chosen: DotDirectProfile
                    if let matched = DotDirectProtocol.selectDotProfile(
                        from: profiles,
                        boundIdentifier: targetRoomId.isEmpty ? nil : targetRoomId
                    ) {
                        chosen = matched
                    } else {
                        chosen = try await DotDirectClient.shared.createProfile(
                            credentials: credentials,
                            displayName: "Dot",
                            hasExisting: false
                        )
                        self.dotProfiles = [chosen]
                    }
                    targetRoomId = chosen.messagingRoomId
                    targetDotId = chosen.id
                    self.dotDirectActiveDotIdByBotId[botId] = chosen.id
                    if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                        self.snapshot.bots[idx].activeSessionId = chosen.messagingRoomId
                    }
                }

                let finalReplies = try await DotDirectClient.shared.sendAndWatchRoomReply(
                    credentials: credentials,
                    dotId: targetDotId,
                    roomId: targetRoomId,
                    text: text,
                    attachments: attachments,
                    onReply: { [weak self] replies in
                        await MainActor.run {
                            guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                            self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                            let mapped = DotDirectProtocol.toSyncedMessages(
                                roomMessages: replies,
                                botId: botId,
                                accountId: accountId
                            )
                            for m in mapped {
                                let cleanId = DotDirectProtocol.cleanMessageId(m.id)
                                self.snapshot.messages[botId]?.removeAll {
                                    $0.id == "dot_u_\(cleanId)" && m.role == "bot"
                                }
                                self.appendOrUpdateMessage(botId: botId, message: m)
                            }
                        }
                    },
                    onActivity: { [weak self] label in
                        await MainActor.run {
                            guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                            if let label, !label.isEmpty {
                                self.flushPendingChatPartial(botId: botId)
                            }
                            if let label, !label.isEmpty,
                               let idx = self.snapshot.messages[botId]?.firstIndex(where: { $0.id == replyId }) {
                                self.snapshot.messages[botId]?[idx].tools = [
                                    SyncedToolCall(id: "\(replyId)_thinking", name: "Thinking", status: "running", summary: label)
                                ]
                            }
                        }
                    }
                )

                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                var mappedFinal = DotDirectProtocol.toSyncedMessages(
                    roomMessages: finalReplies,
                    botId: botId,
                    accountId: accountId
                )
                for idx in mappedFinal.indices {
                    if let media = mappedFinal[idx].media, !media.isEmpty {
                        mappedFinal[idx].media = await DotDirectClient.shared.resolveMediaParts(
                            credentials: credentials,
                            parts: media
                        )
                    }
                }
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                for m in mappedFinal {
                    let cleanId = DotDirectProtocol.cleanMessageId(m.id)
                    self.snapshot.messages[botId]?.removeAll {
                        $0.id == "dot_u_\(cleanId)" && m.role == "bot"
                    }
                    self.appendOrUpdateMessage(botId: botId, message: m)
                }
                if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                    self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                }
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshDotDirectHistory(for: currentBot, force: true)
                }
            } catch let err as DotDirectError where err.isAuthFailure {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.dotDirectAuthExpired = true
                self.dotDirectStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
            } catch let err as DotDirectError {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.dotDirectStatusError = err.localizedDescription
                switch err {
                case .turnUnconfirmed(let checkpoint, let partial, _):
                    self.dotNativeThreadByBotId[botId] = checkpoint.threadId
                    self.dotNativePendingByBotId[botId] = DotPendingNativeTurn(
                        checkpoint: checkpoint, userMessageId: optimisticUserMsg.id, replyMessageId: replyId
                    )
                    self.persistDotNativeBindings()
                    if !partial.text.isEmpty {
                        self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(
                            id: replyId, botId: botId, accountId: accountId, role: "bot",
                            text: partial.text, createdAt: placeholderReply.createdAt,
                            tools: partial.tools.isEmpty ? nil : partial.tools
                        ))
                    } else {
                        self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                    }
                    self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id,
                        delivery: checkpoint.turnId == nil ? "accepted" : "sent", error: err.localizedDescription)
                    self.flushCacheToDisk()
                    return
                case .turnInterrupted(let partial, _):
                    self.dotNativePendingByBotId.removeValue(forKey: botId)
                    self.persistDotNativeBindings()
                    if !partial.text.isEmpty {
                        self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(
                            id: replyId, botId: botId, accountId: accountId, role: "bot",
                            text: partial.text, createdAt: placeholderReply.createdAt,
                            tools: partial.tools.isEmpty ? nil : partial.tools
                        ))
                    } else {
                        self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                    }
                    self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: err.localizedDescription)
                    self.flushCacheToDisk()
                    return
                case .httpError, .emptyReply:
                    // A known server rejection or completed empty reply is not uncertain delivery.
                    self.dotNativePendingByBotId.removeValue(forKey: botId)
                    self.persistDotNativeBindings()
                default: break
                }
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                if case .turnTimedOut = err {
                    self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                    self.scheduleCacheSave()
                    return
                }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshDotDirectHistory(for: currentBot, force: true)
                }
            } catch {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.dotDirectStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        dotDirectTasks[botId] = task
    }

}
