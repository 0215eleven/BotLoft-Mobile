import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
    // MARK: - Direct Hark (Mobile Direct Native Chat)

    public static let localDirectHarkBotId = "bot_ios_hark_direct"

    public func completeHarkDirectLogin(_ credentials: HarkDirectCredentials) {
        harkDirectCredentials = credentials
        harkDirectAuthExpired = false
        harkDirectStatusError = nil
        if !KeychainStore.saveHarkDirectCredentials(credentials) {
            harkDirectStatusError = String(localized: "Credentials.KeychainSaveFailed", defaultValue: "Signed in, but the sign-in could not be saved to the Keychain. You may need to sign in again after restarting the app.")
        }
        ensureNativeHarkBotIfNeeded(credentials: credentials)
    }

    public func signOutHarkDirect() {
        for (_, task) in harkDirectWatchTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(harkDirectGeneration.keys)
        for botId in allBotIds {
            bumpHarkDirectGeneration(for: botId)
        }
        harkDirectWatchTasks.removeAll()
        harkDirectWatchTokens.removeAll()
        pendingDirectHarkProjects.removeAll()
        harkDirectCredentials = nil
        harkDirectAuthExpired = false
        harkDirectStatusError = nil
        KeychainStore.clearHarkDirectCredentials()
        Task { await HarkDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .hark && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

     func ensureNativeHarkBotIfNeeded(credentials: HarkDirectCredentials) {
        if snapshot.bots.contains(where: { $0.platformId == .hark && !$0.isStandaloneWeb }) {
            return
        }
        let accountId = "acc_ios_hark_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .hark,
            displayName: credentials.displayName ?? "Hark",
            handle: credentials.handle ?? "app.hark.com",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectHarkBotId,
            platformId: .hark,
            name: "Hark",
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshHarkDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isHarkDirectActive(for: bot),
              let credentials = harkDirectCredentials,
              isHarkDirectSignedIn else { return }

        harkDirectHistoryLoadingBotId = bot.id
        defer {
            if harkDirectHistoryLoadingBotId == bot.id {
                harkDirectHistoryLoadingBotId = nil
            }
        }

        do {
            let latestBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
            let startGeneration = harkDirectGeneration[latestBot.id] ?? 0
            let conversationId = try await resolveDirectHarkConversationId(for: latestBot, credentials: credentials)
            try await reconcileHarkDirectHistory(
                botId: latestBot.id,
                accountId: latestBot.activeAccountId,
                conversationId: conversationId,
                credentials: credentials,
                force: force,
                expectedGeneration: startGeneration
            )
        } catch let err as HarkDirectError where err.isAuthFailure {
            harkDirectAuthExpired = true
            harkDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            harkDirectStatusError = error.localizedDescription
        }
    }

    /// Full transcript reconciliation via `/api/sync/poll?first=1`.
    /// Called after every watch completion/timeout, on returning to chat, on project switch,
    /// and on pull-to-refresh so no server reply is ever missed.
     func reconcileHarkDirectHistory(
        botId: String,
        accountId: String,
        conversationId: String,
        credentials: HarkDirectCredentials,
        force: Bool,
        expectedGeneration: UInt64? = nil
    ) async throws {
        let history = try await HarkDirectClient.shared.fetchHistory(
            credentials: credentials,
            conversationId: conversationId
        )
        // Discard stale poll if a newer send, project switch, project create, stop, or sign-out
        // occurred while this reconciliation request was in flight.
        if let expectedGeneration, (harkDirectGeneration[botId] ?? 0) != expectedGeneration {
            return
        }
        // Guard against stale response if user switched projects while the poll was in flight.
        if let currentBot = snapshot.bots.first(where: { $0.id == botId }),
           let activeCid = currentBot.activeSessionId,
           !activeCid.isEmpty,
           activeCid != conversationId {
            return
        }
        // Avoid clobbering an active streaming watch unless explicitly forced (e.g. pull-to-refresh).
        if !force && harkDirectWatchTasks[botId] != nil {
            return
        }

        // History only lists what a message carries, so keep the media already shown locally:
        // photos the user sent and reply images downloaded earlier. Files in a reply become
        // cards straight away; they are downloaded only when opened.
        var localMediaById: [String: [SyncedMediaPart]] = [:]
        for message in snapshot.messages[botId] ?? [] {
            if let media = message.media, !media.isEmpty {
                localMediaById[message.id] = media
            }
        }
        let synced = history.map { item -> SyncedMessage in
            var message = item.toSyncedMessage(botId: botId, accountId: accountId)
            if let media = localMediaById[message.id],
               media.contains(where: { !HarkFileReference.isReference($0.path) }) {
                message.media = media
            } else if item.isAssistantRole {
                let fileCards = HarkMediaItem.fileParts(from: item.mediaItems)
                if !fileCards.isEmpty {
                    message.media = fileCards
                }
            }
            return message
        }
        // Preserve any local user message still in `"sending"` state if the server hasn't indexed it yet.
        let sendingLocal = (snapshot.messages[botId] ?? []).filter { msg in
            msg.isUser && msg.delivery == "sending" && !synced.contains(where: { $0.id == msg.id })
        }
        let merged = synced + sendingLocal
        if !merged.isEmpty || (snapshot.messages[botId]?.isEmpty ?? true) || force {
            pendingDeltas.removeValue(forKey: botId)
            snapshot.messages[botId] = merged
            harkDirectStatusError = nil
            scheduleCacheSave()
            resolveHarkReplyMedia(botId: botId, history: history, credentials: credentials)
        }
    }

    /// How many of the newest image replies are filled in per history refresh.
     static let harkReplyMediaBatch = 6

    /// Downloads the images of recent Hark replies that are still shown without them.
     func resolveHarkReplyMedia(
        botId: String,
        history: [HarkChatMessage],
        credentials: HarkDirectCredentials
    ) {
        let shown = snapshot.messages[botId] ?? []
        let pending = history
            .filter { item in
                item.isAssistantRole
                    && item.mediaItems.contains(where: { $0.kind == "image" })
                    && !(shown.first(where: { $0.id == item.id })?.media ?? []).contains(where: { $0.kind == "image" })
            }
            .suffix(Self.harkReplyMediaBatch)
        guard !pending.isEmpty else { return }
        Task { [weak self] in
            for item in pending {
                let media = await HarkDirectClient.shared.resolveMediaItems(
                    credentials: credentials,
                    items: item.mediaItems
                )
                guard let self, media.contains(where: { $0.kind == "image" }) else { continue }
                // The chat may show another project by now; then the message is simply not there.
                guard let index = self.snapshot.messages[botId]?.firstIndex(where: { $0.id == item.id }),
                      !(self.snapshot.messages[botId]?[index].media ?? []).contains(where: { $0.kind == "image" })
                else { continue }
                self.snapshot.messages[botId]?[index].media = media
                self.scheduleCacheSave()
            }
        }
    }

    /// Downloads a file a Hark reply carries and returns where it was saved on this device.
    public func downloadHarkReplyFile(_ part: SyncedMediaPart) async throws -> URL {
        guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else {
            throw harkDirectAuthExpired ? HarkDirectError.sessionExpired : HarkDirectError.notSignedIn
        }
        guard let reference = HarkFileReference(path: part.path) else {
            throw HarkDirectError.invalidResponse
        }
        return try await HarkDirectClient.shared.downloadReplyFile(
            credentials: credentials,
            reference: reference,
            fileName: part.name
        )
    }

     func resolveDirectHarkConversationId(
        for bot: SyncedBot,
        credentials: HarkDirectCredentials
    ) async throws -> String {
        if let existing = bot.activeSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let resolved = try await HarkDirectClient.shared.resolveMainConversationId(credentials: credentials)
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }),
           (snapshot.bots[idx].activeSessionId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            snapshot.bots[idx].activeSessionId = resolved
            scheduleCacheSave()
        }
        return resolved
    }

     func sendDirectHarkMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)

        guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else {
            let err = harkDirectAuthExpired ? HarkDirectError.sessionExpired : HarkDirectError.notSignedIn
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: err.localizedDescription
            )
            return
        }

        harkDirectStatusError = nil
        let existingIds = Set((snapshot.messages[bot.id] ?? []).map(\.id))
        let sendGeneration = bumpHarkDirectGeneration(for: bot.id)

        do {
            let latestBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
            let conversationId = try await resolveDirectHarkConversationId(for: latestBot, credentials: credentials)
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }

            let ack = try await HarkDirectClient.shared.sendMessage(
                credentials: credentials,
                conversationId: conversationId,
                text: text,
                attachments: attachments
            )
            // If user switched/created a project, stopped, signed out, or started a newer send
            // while sendMessage was awaiting its acknowledgment, discard cleanly so we never
            // write this old project's message or start an orphan watch into the new project.
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }
            if let currentActive = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId,
               !currentActive.isEmpty,
               currentActive != conversationId {
                return
            }

            // Reconcile optimistic user message with server-assigned ID if provided.
            if let serverUserId = ack.userMessageId, !serverUserId.isEmpty {
                var list = snapshot.messages[bot.id] ?? []
                if let idx = list.firstIndex(where: { $0.id == optimisticUserMsg.id }) {
                    list[idx] = SyncedMessage(
                        id: serverUserId,
                        botId: bot.id,
                        accountId: latestBot.activeAccountId,
                        role: "user",
                        text: text,
                        createdAt: optimisticUserMsg.createdAt,
                        delivery: "sent",
                        media: optimisticUserMsg.media
                    )
                    snapshot.messages[bot.id] = list
                }
            } else {
                markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
            }
            scheduleCacheSave()

            // Cancel any prior watch cleanly; tag this watch with a unique token so a cancelled
            // prior watch can NEVER clear the new watch's task entry or typing indicator.
            harkDirectWatchTasks[bot.id]?.cancel()
            let watchToken = UUID()
            harkDirectWatchTokens[bot.id] = watchToken
            typingByBotId[bot.id] = true

            let botId = bot.id
            let accountId = latestBot.activeAccountId
            let botName = latestBot.name

            let watchTask = Task { @MainActor [weak self] in
                guard let self else { return }
                var shouldReconcile = false
                do {
                    let result = try await HarkDirectClient.shared.watchReply(
                        credentials: credentials,
                        conversationId: conversationId,
                        sendAck: ack,
                        afterMessageIds: existingIds
                    ) { msg, isDone in
                        await MainActor.run {
                            guard self.harkDirectWatchTokens[botId] == watchToken,
                                  self.harkDirectGeneration[botId] == sendGeneration else { return }
                            let synced = msg.toSyncedMessage(botId: botId, accountId: accountId)
                            if isDone {
                                self.pendingDeltas.removeValue(forKey: botId)
                                self.typingByBotId[botId] = false
                                self.appendOrUpdateMessage(botId: botId, message: synced)
                                self.scheduleCacheSave()
                                if !synced.text.isEmpty {
                                    self.postLocalNotification(title: botName, body: String(synced.text.prefix(120)))
                                }
                            } else {
                                if self.typingByBotId[botId] != true {
                                    self.typingByBotId[botId] = true
                                }
                                if !synced.text.isEmpty || !(synced.tools?.isEmpty ?? true) {
                                    self.pendingDeltas[botId] = synced
                                    self.scheduleDeltaFlush()
                                }
                            }
                        }
                    }

                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                    if let reply = result.reply {
                        let synced = reply.toSyncedMessage(botId: botId, accountId: accountId)
                        self.pendingDeltas.removeValue(forKey: botId)
                        self.appendOrUpdateMessage(botId: botId, message: synced)
                        self.scheduleCacheSave()
                    }
                    switch result.outcome {
                    case .completed:
                        self.harkDirectStatusError = nil
                        shouldReconcile = true
                    case .cancelled:
                        self.harkDirectStatusError = nil
                    case .failed, .timedOut:
                        self.harkDirectStatusError = result.errorMessage ?? HarkDirectError.timedOut.localizedDescription
                        shouldReconcile = true
                    }
                } catch let err as HarkDirectError where err.isAuthFailure {
                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                    self.harkDirectAuthExpired = true
                    self.harkDirectStatusError = err.localizedDescription
                } catch is CancellationError {
                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                } catch {
                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                    self.harkDirectStatusError = error.localizedDescription
                    shouldReconcile = true
                }

                // Always reconcile with `/api/sync/poll?first=1` after watch finishes or times out
                // so any reply missed by SSE/ID matching is pulled cleanly into the chat UI,
                // while discarding the poll if a newer send or project switch supersedes this turn.
                if shouldReconcile && self.harkDirectGeneration[botId] == sendGeneration {
                    try? await self.reconcileHarkDirectHistory(
                        botId: botId,
                        accountId: accountId,
                        conversationId: conversationId,
                        credentials: credentials,
                        force: false,
                        expectedGeneration: sendGeneration
                    )
                    if self.harkDirectGeneration[botId] == sendGeneration,
                       let updatedBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                        self.refreshHarkProjects(for: updatedBot)
                    }
                }
            }
            harkDirectWatchTasks[bot.id] = watchTask
        } catch let err as HarkDirectError where err.isAuthFailure {
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }
            harkDirectAuthExpired = true
            harkDirectStatusError = err.localizedDescription
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
        } catch {
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }
            harkDirectStatusError = error.localizedDescription
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
        }
    }

    // MARK: - Hark projects (direct on-device API)

    /// Bot whose Hark project switch / create is in flight (drives the header spinner).
    public var harkProjectBusyBotId: String?
    public var harkProjectError: String?

    public func canManageHarkProjects(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .hark, !bot.isStandaloneWeb else { return false }
        if isHarkDirectActive(for: bot) {
            return isHarkDirectSignedIn
        }
        return false
    }

    public func switchHarkProject(for bot: SyncedBot, projectId: String) {
        guard canManageHarkProjects(for: bot), bot.activeSessionId != projectId else { return }
        harkProjectError = nil
        harkProjectBusyBotId = bot.id

        if isHarkDirectActive(for: bot) {
            bumpHarkDirectGeneration(for: bot.id)
            harkDirectWatchTokens.removeValue(forKey: bot.id)
            harkDirectWatchTasks.removeValue(forKey: bot.id)?.cancel()
            pendingDeltas.removeValue(forKey: bot.id)
            typingByBotId[bot.id] = false
            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].activeSessionId = projectId
            }
            snapshot.messages[bot.id] = []
            scheduleCacheSave()
            let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
            Task {
                await refreshHarkDirectHistory(for: updatedBot, force: true)
                if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
            }
            return
        }

        harkProjectBusyBotId = nil
    }

    public func createHarkProject(for bot: SyncedBot, title: String) {
        guard canManageHarkProjects(for: bot) else { return }
        harkProjectError = nil
        harkProjectBusyBotId = bot.id
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)

        if isHarkDirectActive(for: bot) {
            guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else {
                harkProjectBusyBotId = nil
                return
            }
            let createGeneration = bumpHarkDirectGeneration(for: bot.id)
            harkDirectWatchTokens.removeValue(forKey: bot.id)
            harkDirectWatchTasks.removeValue(forKey: bot.id)?.cancel()
            pendingDeltas.removeValue(forKey: bot.id)
            typingByBotId[bot.id] = false
            Task {
                do {
                    let newId = try await HarkDirectClient.shared.createProject(
                        credentials: credentials,
                        title: trimmed
                    )
                    guard harkDirectGeneration[bot.id] == createGeneration else {
                        if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
                        return
                    }
                    let displayTitle = trimmed.isEmpty ? "新项目" : trimmed
                    var pending = pendingDirectHarkProjects[bot.id] ?? []
                    pending.insert(HarkPendingProject(id: newId, title: displayTitle), at: 0)
                    pendingDirectHarkProjects[bot.id] = pending

                    bumpHarkDirectGeneration(for: bot.id)
                    if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                        snapshot.bots[idx].activeSessionId = newId
                        let existingRows = snapshot.bots[idx].harkProjects ?? []
                        snapshot.bots[idx].harkProjects = HarkProjectsMerge.merge(rows: existingRows, pending: pending)
                    }
                    snapshot.messages[bot.id] = []
                    scheduleCacheSave()

                    if let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) {
                        await refreshHarkDirectProjectsNow(for: updatedBot, credentials: credentials)
                        await refreshHarkDirectHistory(for: updatedBot, force: true)
                    }
                } catch let err as HarkDirectError where err.isAuthFailure {
                    harkDirectAuthExpired = true
                    harkProjectError = err.localizedDescription
                } catch {
                    harkProjectError = error.localizedDescription
                }
                if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
            }
            return
        }

        harkProjectBusyBotId = nil
    }

    public func refreshHarkProjects(for bot: SyncedBot) {
        guard canManageHarkProjects(for: bot) else { return }
        if isHarkDirectActive(for: bot) {
            guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else { return }
            Task {
                await refreshHarkDirectProjectsNow(for: bot, credentials: credentials)
            }
            return
        }
    }

     func refreshHarkDirectProjectsNow(
        for bot: SyncedBot,
        credentials: HarkDirectCredentials
    ) async {
        do {
            let rows = try await HarkDirectClient.shared.listProjects(credentials: credentials)
            let pending = pendingDirectHarkProjects[bot.id] ?? []
            let merged = HarkProjectsMerge.merge(rows: rows, pending: pending)
            pendingDirectHarkProjects[bot.id] = HarkProjectsMerge.prune(rows: rows, pending: pending)

            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].harkProjects = merged
                let active = snapshot.bots[idx].activeSessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if active.isEmpty, let fallback = merged.first(where: \.isMain) ?? merged.first {
                    snapshot.bots[idx].activeSessionId = fallback.id
                }
                scheduleCacheSave()
            }
            harkProjectError = nil
        } catch let err as HarkDirectError where err.isAuthFailure {
            harkDirectAuthExpired = true
            harkProjectError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            harkProjectError = error.localizedDescription
        }
    }

}
