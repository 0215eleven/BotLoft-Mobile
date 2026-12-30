import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
    // MARK: - Direct Gemini Web (Mobile Direct Native Chat)

    public static let localDirectGeminiWebBotId = "bot_ios_gemini_web_direct"

    public func completeGeminiWebDirectLogin(_ credentials: GeminiWebDirectCredentials) {
        geminiWebDirectCredentials = credentials
        geminiWebDirectAuthExpired = false
        geminiWebDirectStatusError = nil
        if !KeychainStore.saveGeminiWebDirectCredentials(credentials) {
            geminiWebDirectStatusError = String(localized: "Credentials.KeychainSaveFailed", defaultValue: "Signed in, but the sign-in could not be saved to the Keychain. You may need to sign in again after restarting the app.")
        }
        ensureNativeGeminiWebBotIfNeeded(credentials: credentials)
        startGeminiWebKeepalive()
        Task {
            await refreshGeminiWebModels(force: true)
            await refreshGeminiWebConversations()
        }
    }

    /// Saves cookies Google rotated for the sign-in that is still the current one.
     func storeRotatedGeminiWebCookies(_ rotated: [GeminiWebDirectCookie], sessionKey: String) {
        guard let current = geminiWebDirectCredentials,
              GeminiWebDirectAuth.rotationSessionKey(for: current) == sessionKey else { return }
        let updated = GeminiWebDirectAuth.applyingRotatedCookies(rotated, to: current)
        guard updated != current else { return }
        geminiWebDirectCredentials = updated
        KeychainStore.saveGeminiWebDirectCredentials(updated)
    }

    /// Keeps the Gemini Web sign-in alive while the app is open: one rotation attempt at
    /// launch and then every eight minutes. The client applies the pause after HTTP 429 or a
    /// rejected sign-in, so this loop only has to ask.
     func startGeminiWebKeepalive() {
        geminiWebKeepaliveTask?.cancel()
        geminiWebKeepaliveTask = nil
        guard isGeminiWebDirectSignedIn, isWorkspaceLoaded, geminiWebKeepaliveHandlerReady,
              UIApplication.shared.applicationState == .active else { return }
        geminiWebKeepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let credentials = self?.geminiWebDirectCredentials,
                      self?.isGeminiWebDirectSignedIn == true else { return }
                await GeminiWebDirectClient.shared.rotateCookiesIfDue(credentials: credentials)
                try? await Task.sleep(
                    nanoseconds: UInt64(GeminiWebDirectAuth.rotateIntervalSeconds) * 1_000_000_000
                )
            }
        }
    }

    func pauseGeminiWebKeepalive() {
        geminiWebKeepaliveTask?.cancel()
        geminiWebKeepaliveTask = nil
    }

    public func signOutGeminiWebDirect() {
        for (_, task) in geminiWebDirectTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(geminiWebDirectGeneration.keys)
        for botId in allBotIds {
            bumpGeminiWebDirectGeneration(for: botId)
        }
        geminiWebDirectTasks.removeAll()
        for botId in allBotIds { pendingDeltas.removeValue(forKey: botId) }
        geminiWebKeepaliveTask?.cancel()
        geminiWebKeepaliveTask = nil
        geminiWebDirectCredentials = nil
        geminiWebDirectAuthExpired = false
        geminiWebDirectStatusError = nil
        geminiWebModels = []
        geminiWebConversations = []
        KeychainStore.clearGeminiWebDirectCredentials()
        Task { await GeminiWebDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .geminiWeb && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

     func ensureNativeGeminiWebBotIfNeeded(credentials: GeminiWebDirectCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .geminiWeb && !$0.isStandaloneWeb }) {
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
        let accountId = "acc_ios_gemini_web_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .geminiWeb,
            displayName: credentials.displayName ?? "Gemini Web",
            handle: credentials.email ?? "gemini.google.com",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectGeminiWebBotId,
            platformId: .geminiWeb,
            name: "Gemini Web",
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshGeminiWebModels(force: Bool = false) async {
        guard let credentials = geminiWebDirectCredentials, isGeminiWebDirectSignedIn else { return }
        if geminiWebModelsLoading && !force { return }
        geminiWebModelsLoading = true
        defer { geminiWebModelsLoading = false }
        do {
            let fetched = try await GeminiWebDirectClient.shared.listModels(credentials: credentials, forceRefresh: force)
            geminiWebModels = fetched
            if !selectedGeminiWebModelId.isEmpty && !fetched.contains(where: { $0.id == selectedGeminiWebModelId }) {
                selectedGeminiWebModelId = ""
            }
        } catch let err as GeminiWebDirectError where err.isAuthFailure {
            geminiWebDirectAuthExpired = true
            geminiWebDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            // Keep existing cached model list on transient errors.
        }
    }

    public func selectGeminiWebModel(id: String) {
        selectedGeminiWebModelId = id
    }

    public func refreshGeminiWebConversations() async {
        guard let credentials = geminiWebDirectCredentials, isGeminiWebDirectSignedIn else { return }
        geminiWebConversationsLoading = true
        defer { geminiWebConversationsLoading = false }
        do {
            let list = try await GeminiWebDirectClient.shared.listConversations(credentials: credentials, pageSize: 30)
            geminiWebConversations = list
            geminiWebDirectStatusError = nil
        } catch let err as GeminiWebDirectError where err.isAuthFailure {
            geminiWebDirectAuthExpired = true
            geminiWebDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            geminiWebDirectStatusError = error.localizedDescription
        }
    }

    public func switchGeminiWebConversation(for bot: SyncedBot, conversationId: String) {
        guard isGeminiWebDirectActive(for: bot) else { return }
        let normalized = GeminiWebDirectProtocol.normalizeConversationId(conversationId)
        guard !normalized.isEmpty else { return }
        bumpGeminiWebDirectGeneration(for: bot.id)
        geminiWebDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = normalized
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
        let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
        Task {
            await refreshGeminiWebDirectHistory(for: updatedBot, force: true)
        }
    }

    public func startNewGeminiWebConversation(for bot: SyncedBot) {
        guard isGeminiWebDirectActive(for: bot) else { return }
        pendingDeltas.removeValue(forKey: bot.id)
        bumpGeminiWebDirectGeneration(for: bot.id)
        geminiWebDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = nil
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
    }

    public func refreshGeminiWebDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isGeminiWebDirectActive(for: bot),
              let credentials = geminiWebDirectCredentials,
              isGeminiWebDirectSignedIn else { return }
        if !force && geminiWebDirectTasks[bot.id] != nil { return }

        let sessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId
        guard let sessionId, !sessionId.isEmpty else { return }

        let gen = geminiWebDirectGeneration[bot.id] ?? 0
        geminiWebDirectHistoryLoadingBotId = bot.id
        defer {
            if geminiWebDirectHistoryLoadingBotId == bot.id {
                geminiWebDirectHistoryLoadingBotId = nil
            }
        }

        do {
            let transcript = try await GeminiWebDirectClient.shared.getConversation(
                credentials: credentials,
                conversationId: sessionId
            )
            guard (geminiWebDirectGeneration[bot.id] ?? 0) == gen else { return }
            var mapped = GeminiWebDirectProtocol.toSyncedMessages(
                transcript: transcript,
                botId: bot.id,
                accountId: bot.activeAccountId
            )
            // Download any authenticated Google media URLs (generated images) into data: URIs so UI renders & saves them.
            for idx in mapped.indices {
                if let media = mapped[idx].media, !media.isEmpty {
                    let resolved = await GeminiWebDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: media
                    )
                    mapped[idx].media = resolved
                }
            }
            guard (geminiWebDirectGeneration[bot.id] ?? 0) == gen else { return }
            if !mapped.isEmpty {
                mapped = GeminiWebDirectProtocol.mergeHistory(server: mapped, local: snapshot.messages[bot.id] ?? [])
                snapshot.messages[bot.id] = mapped
                if let lastTs = mapped.last?.createdAt,
                   let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                    snapshot.bots[idx].lastActivityAt = max(snapshot.bots[idx].lastActivityAt, lastTs)
                }
                scheduleCacheSave()
            }
            geminiWebDirectStatusError = nil
        } catch let err as GeminiWebDirectError where err.isAuthFailure {
            geminiWebDirectAuthExpired = true
            geminiWebDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            geminiWebDirectStatusError = error.localizedDescription
        }
    }

     func sendDirectGeminiWebMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        guard let credentials = geminiWebDirectCredentials, isGeminiWebDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "GeminiWeb.Direct.NotSignedIn", defaultValue: "Sign in to Gemini Web to chat directly from this iPhone.")
            )
            return
        }

        pendingDeltas.removeValue(forKey: bot.id)
        let generation = bumpGeminiWebDirectGeneration(for: bot.id)
        geminiWebDirectTasks.removeValue(forKey: bot.id)?.cancel()

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "geminiweb_reply_\(UUID().uuidString.prefix(12))"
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
        geminiWebDirectStatusError = nil

        let activeSessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId
        let chosenModel = selectedGeminiWebModel
        let botId = bot.id
        let accountId = bot.activeAccountId

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let finalSnap = try await GeminiWebDirectClient.shared.streamMessage(
                    credentials: credentials,
                    text: text,
                    conversationId: activeSessionId,
                    model: chosenModel,
                    attachments: attachments
                ) { [weak self] partial in
                    await MainActor.run {
                        guard let self, (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                        let msg = SyncedMessage(
                            id: replyId,
                            botId: botId,
                            accountId: accountId,
                            role: "bot",
                            text: partial.renderedTextWithCitations,
                            createdAt: placeholderReply.createdAt,
                            tools: partial.tools.isEmpty ? nil : partial.tools,
                            media: partial.media.isEmpty ? nil : partial.media
                        )
                        self.enqueueChatPartial(botId: botId, message: msg)
                    }
                }

                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                let resolvedMedia: [SyncedMediaPart]
                if finalSnap.media.isEmpty {
                    resolvedMedia = []
                } else {
                    resolvedMedia = await GeminiWebDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: finalSnap.media
                    )
                }
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }

                self.pendingDeltas.removeValue(forKey: botId)
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                let finalMsg = SyncedMessage(
                    id: finalSnap.candidateId.isEmpty ? replyId : finalSnap.candidateId,
                    botId: botId,
                    accountId: accountId,
                    role: "bot",
                    text: finalSnap.renderedTextWithCitations,
                    createdAt: Date().timeIntervalSince1970 * 1000,
                    tools: finalSnap.tools.isEmpty ? nil : finalSnap.tools,
                    media: resolvedMedia.isEmpty ? nil : resolvedMedia
                )
                if finalMsg.id != replyId {
                    self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                }
                self.appendOrUpdateMessage(botId: botId, message: finalMsg)

                if !finalSnap.conversationId.isEmpty {
                    let normConvId = GeminiWebDirectProtocol.normalizeConversationId(finalSnap.conversationId)
                    if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                        self.snapshot.bots[idx].activeSessionId = normConvId
                        self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                    }
                }
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()

                // Refresh conversation list in the background so new chats appear immediately.
                await self.refreshGeminiWebConversations()
            } catch let err as GeminiWebDirectError where err.isAuthFailure {
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.geminiWebDirectAuthExpired = true
                self.geminiWebDirectStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                // A newer send may already own this bot's typing state and task handle.
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
            } catch let err as GeminiWebDirectError {
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.geminiWebDirectStatusError = err.localizedDescription
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
                // Reconcile against history in case server completed generation despite stream drop.
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshGeminiWebDirectHistory(for: currentBot, force: true)
                }
            } catch {
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.geminiWebDirectStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        geminiWebDirectTasks[botId] = task
    }

    // MARK: - Retired Gemini OAuth

    /// Gemini OAuth sign-in was retired on 2026-06-18. Removes what an older build may have left
    /// behind. Cached Gemini OAuth bots are already skipped when the workspace cache is decoded.
     func cleanUpRetiredGeminiOAuth() {
        KeychainStore.clearLegacyGeminiOAuthCredentials()
        UserDefaults.standard.removeObject(forKey: "botloft.ios.geminiOAuth.selectedModelId")
        if snapshot.messages.removeValue(forKey: "bot_ios_gemini_oauth_direct") != nil {
            saveCacheToDisk()
        }
    }

}
