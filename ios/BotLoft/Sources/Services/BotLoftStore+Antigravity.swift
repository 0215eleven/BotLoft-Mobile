import Foundation

extension BotLoftStore {
    public static let antigravityRelayBotId = "bot_ios_antigravity_relay"
    public var isAntigravityRelaySignedIn: Bool {
        antigravityRelayCredentials != nil && !antigravityRelayAuthExpired
    }

    public func isAntigravityRelayActive(for bot: SyncedBot) -> Bool {
        bot.platformId == .antigravity && !bot.isStandaloneWeb
    }

    public func antigravityModel(for bot: SyncedBot) -> String {
        antigravityModelSelections["chat:\(bot.activeSessionId ?? bot.id)"] ?? AntigravityRelayModel.defaultId
    }

    public func selectAntigravityModel(_ model: String, for bot: SyncedBot) {
        guard isAntigravityRelayActive(for: bot), antigravityModels.contains(where: { $0.id == model }) else { return }
        antigravityModelSelections["chat:\(bot.activeSessionId ?? bot.id)"] = model
    }

    public func antigravityRoomModel(roomId: String, botId: String) -> String {
        antigravityModelSelections["room:\(roomId):\(botId)"] ?? AntigravityRelayModel.defaultId
    }

    public func selectAntigravityRoomModel(_ model: String, roomId: String, botId: String) {
        guard antigravityModels.contains(where: { $0.id == model }),
              snapshot.collaborationRooms.contains(where: { room in
                  room.id == roomId && room.members.contains(where: { $0.botId == botId })
              }) else { return }
        antigravityModelSelections["room:\(roomId):\(botId)"] = model
    }

    public func refreshAntigravityModels() async {
        guard let credentials = antigravityRelayCredentials, !antigravityModelsLoading else { return }
        antigravityModelsLoading = true
        defer { antigravityModelsLoading = false }
        do {
            let models = try await AntigravityRelayClient.shared.models(credentials: credentials)
            guard credentials == antigravityRelayCredentials else { return }
            antigravityModels = models
            antigravityRelayStatusError = nil
        } catch {
            guard credentials == antigravityRelayCredentials else { return }
            antigravityRelayStatusError = error.localizedDescription
            if case AntigravityRelayError.unauthorized = error { antigravityRelayAuthExpired = true }
        }
    }

    public func refreshAntigravityUsage() async {
        guard let credentials = antigravityRelayCredentials, !antigravityUsageLoading else { return }
        antigravityUsageLoading = true
        defer { antigravityUsageLoading = false }
        do {
            let usage = try await AntigravityRelayClient.shared.usage(credentials: credentials)
            guard credentials == antigravityRelayCredentials else { return }
            antigravityUsage = usage
        } catch {
            guard credentials == antigravityRelayCredentials else { return }
            antigravityRelayStatusError = error.localizedDescription
            if case AntigravityRelayError.unauthorized = error { antigravityRelayAuthExpired = true }
        }
    }

    func persistAntigravityPending() {
        if let data = try? JSONEncoder().encode(antigravityPendingByBotId) {
            UserDefaults.standard.set(data, forKey: Self.antigravityPendingKey)
        }
    }

    @discardableResult
    public func completeAntigravityRelaySetup(_ credentials: AntigravityRelayCredentials) -> Bool {
        guard KeychainStore.saveAntigravityRelayCredentials(credentials) else {
            antigravityRelayStatusError = "Relay sign-in could not be saved to the Keychain."
            return false
        }
        if antigravityRelayCredentials?.baseURL != credentials.baseURL {
            antigravityPendingByBotId.removeAll()
            persistAntigravityPending()
        }
        antigravityRelayCredentials = credentials
        antigravityModels = []
        antigravityUsage = []
        antigravityRelayAuthExpired = false
        antigravityRelayStatusError = nil
        ensureNativeAntigravityBot()
        return true
    }

    public func signOutAntigravityRelay() {
        let credentials = antigravityRelayCredentials
        for (botId, pending) in antigravityPendingByBotId {
            if let credentials { Task { await AntigravityRelayClient.shared.cancel(credentials: credentials, turnId: pending.turnId) } }
            antigravityRelayGeneration[botId, default: 0] &+= 1
            pendingDeltas.removeValue(forKey: botId)
        }
        for task in antigravityRelayTasks.values { task.cancel() }
        for task in antigravityReconcileTasks.values { task.cancel() }
        antigravityRelayTasks.removeAll()
        antigravityReconcileTasks.removeAll()
        antigravityPendingByBotId.removeAll()
        persistAntigravityPending()
        antigravityRelayCredentials = nil
        antigravityModels = []
        antigravityUsage = []
        antigravityRelayAuthExpired = false
        antigravityRelayStatusError = nil
        if var account = snapshot.accounts["acc_ios_antigravity_relay"] {
            account.status = .offline
            snapshot.accounts[account.id] = account
            scheduleCacheSave()
        }
        KeychainStore.clearAntigravityRelayCredentials()
    }

    func ensureNativeAntigravityBot() {
        guard antigravityRelayCredentials != nil else { return }
        let accountId = "acc_ios_antigravity_relay"
        if let account = snapshot.accounts[accountId] {
            var updated = account
            updated.status = isAntigravityRelaySignedIn ? .online : .offline
            snapshot.accounts[accountId] = updated
        } else {
            snapshot.accounts[accountId] = SyncedAccount(id: accountId, platformId: .antigravity,
                displayName: "Antigravity", handle: "Personal relay",
                status: isAntigravityRelaySignedIn ? .online : .offline)
        }
        if snapshot.bots.contains(where: { $0.id == Self.antigravityRelayBotId }) { return }
        let groupId: String
        if let first = snapshot.groups.first { groupId = first.id }
        else { groupId = SyncedGroup.standaloneDefault.id; snapshot.groups.append(.standaloneDefault) }
        let bot = SyncedBot(id: Self.antigravityRelayBotId, platformId: .antigravity, name: "Antigravity",
                            groupId: groupId, activeAccountId: accountId,
                            activeSessionId: "agconv_\(UUID().uuidString.lowercased())")
        snapshot.bots.insert(bot, at: 0)
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
    }

    @discardableResult
    public func createNewAntigravityConversation(for bot: SyncedBot) -> SyncedBot? {
        guard isAntigravityRelayActive(for: bot), isAntigravityRelaySignedIn else { return nil }
        let fresh = SyncedBot(id: "bot_ios_agrelay_\(UUID().uuidString.lowercased())",
                              platformId: .antigravity, name: "Antigravity", groupId: bot.groupId,
                              activeAccountId: bot.activeAccountId,
                              activeSessionId: "agconv_\(UUID().uuidString.lowercased())")
        snapshot.bots.insert(fresh, at: 0)
        snapshot.messages[fresh.id] = []
        scheduleCacheSave()
        return fresh
    }

    func stopAntigravityGeneration(for bot: SyncedBot) {
        antigravityRelayGeneration[bot.id, default: 0] &+= 1
        antigravityRelayTasks.removeValue(forKey: bot.id)?.cancel()
        if let credentials = antigravityRelayCredentials,
           let pending = antigravityPendingByBotId[bot.id] {
            Task { await AntigravityRelayClient.shared.cancel(credentials: credentials, turnId: pending.turnId) }
            scheduleAntigravityReconciliation(botId: bot.id)
        }
    }

    public func ignoreAntigravityPending(for bot: SyncedBot) {
        guard isAntigravityRelayActive(for: bot),
              let pending = antigravityPendingByBotId[bot.id] else { return }
        stopAntigravityGeneration(for: bot)
        antigravityReconcileTasks.removeValue(forKey: bot.id)?.cancel()
        antigravityPendingByBotId.removeValue(forKey: bot.id)
        persistAntigravityPending()
        markMessageDelivery(botId: bot.id, messageId: pending.userMessageId, delivery: "sent", error: nil)
        markMessageDelivery(botId: bot.id, messageId: pending.replyMessageId, delivery: "failed",
                            error: "Unconfirmed relay turn was ignored; its reply may be incomplete.")
        antigravityRelayStatusError = nil
        flushCacheToDisk()
    }

    public func reconcileAntigravityTurn(for bot: SyncedBot) async {
        guard isAntigravityRelayActive(for: bot), isAntigravityRelaySignedIn,
              let credentials = antigravityRelayCredentials,
              let pending = antigravityPendingByBotId[bot.id],
              pending.conversationId == bot.activeSessionId else { return }
        let generation = antigravityRelayGeneration[bot.id] ?? 0
        do {
            let result = try await AntigravityRelayClient.shared.readback(credentials: credentials, turnId: pending.turnId)
            guard antigravityRelayGeneration[bot.id, default: 0] == generation,
                  antigravityPendingByBotId[bot.id]?.turnId == pending.turnId,
                  result.conversationId == pending.conversationId,
                  antigravityRelayCredentials == credentials else { return }
            if !result.text.isEmpty {
                appendOrUpdateMessage(botId: bot.id, message: SyncedMessage(id: pending.replyMessageId,
                    botId: bot.id, accountId: bot.activeAccountId, role: "bot", text: result.text,
                    createdAt: Date().timeIntervalSince1970 * 1000))
            }
            switch result.status {
            case "done", "error", "cancelled", "interrupted":
                let successful = result.status == "done" && !result.text.isEmpty
                markMessageDelivery(botId: bot.id, messageId: pending.userMessageId, delivery: "sent", error: nil)
                if !successful {
                    markMessageDelivery(botId: bot.id, messageId: pending.replyMessageId,
                                        delivery: "failed", error: "Relay turn ended without a confirmed reply.")
                }
                antigravityPendingByBotId.removeValue(forKey: bot.id)
                persistAntigravityPending()
                antigravityReconcileTasks.removeValue(forKey: bot.id)?.cancel()
                antigravityRelayStatusError = successful ? nil : "Relay turn ended; you may retry explicitly."
                flushCacheToDisk()
            case "queued", "running":
                antigravityRelayStatusError = "Original relay turn is still running; check again or ignore and continue."
            default:
                antigravityRelayStatusError = "Relay status is unknown; check again or ignore and continue."
            }
        } catch AntigravityRelayError.missingTurn {
            guard antigravityRelayGeneration[bot.id, default: 0] == generation,
                  antigravityPendingByBotId[bot.id]?.turnId == pending.turnId else { return }
            antigravityPendingByBotId.removeValue(forKey: bot.id)
            persistAntigravityPending()
            markMessageDelivery(botId: bot.id, messageId: pending.userMessageId, delivery: "failed",
                                error: "Relay did not receive this turn. It was not resent automatically.")
            antigravityRelayStatusError = "Relay did not receive the turn; you can retry explicitly."
            flushCacheToDisk()
        } catch {
            if case AntigravityRelayError.unauthorized = error { antigravityRelayAuthExpired = true }
            antigravityRelayStatusError = error.localizedDescription
        }
    }

    func scheduleAntigravityReconciliation(botId: String) {
        guard antigravityReconcileTasks[botId] == nil,
              let checkpoint = antigravityPendingByBotId[botId]?.turnId,
              antigravityRelayCredentials != nil else { return }
        antigravityReconcileTasks[botId] = Task { [weak self] in
            for delay in [UInt64(1), 3, 6] {
                do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { break }
                guard let self, !Task.isCancelled,
                      self.antigravityPendingByBotId[botId]?.turnId == checkpoint,
                      let bot = self.snapshot.bots.first(where: { $0.id == botId }) else { break }
                await self.reconcileAntigravityTurn(for: bot)
            }
            guard let self else { return }
            if self.antigravityPendingByBotId[botId]?.turnId == checkpoint && !Task.isCancelled {
                self.antigravityRelayStatusError = "Relay has not confirmed the turn. Check again or ignore and continue."
            }
            self.antigravityReconcileTasks.removeValue(forKey: botId)
        }
    }

    func sendDirectAntigravityMessage(to bot: SyncedBot, text: String,
                                      attachments: [MobileOutboundAttachment], optimisticUserMsg: SyncedMessage) async {
        guard let credentials = antigravityRelayCredentials, isAntigravityRelaySignedIn,
              let conversationId = bot.activeSessionId else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: "Configure the Antigravity relay first.")
            return
        }
        guard attachments.isEmpty else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: "Relay attachments are not supported.")
            return
        }
        if antigravityPendingByBotId[bot.id] != nil { await reconcileAntigravityTurn(for: bot) }
        guard antigravityPendingByBotId[bot.id] == nil,
              antigravityRelayTasks[bot.id] == nil else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed",
                                error: "Check or ignore the previous relay turn before sending.")
            return
        }
        let botId = bot.id
        let turnId = UUID().uuidString.lowercased()
        let replyId = "ios_agrelay_reply_\(turnId)"
        antigravityRelayGeneration[botId, default: 0] &+= 1
        let generation = antigravityRelayGeneration[botId]!
        let pending = AntigravityPending(turnId: turnId, conversationId: conversationId,
                                         userMessageId: optimisticUserMsg.id, replyMessageId: replyId)
        appendOrUpdateMessage(botId: botId, message: optimisticUserMsg)
        antigravityPendingByBotId[botId] = pending
        persistAntigravityPending()
        typingByBotId[botId] = true
        flushCacheToDisk()
        let createdAt = Date().timeIntervalSince1970 * 1000
        let agent = antigravityRelayAgent
        let model = antigravityModel(for: bot)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let final = try await AntigravityRelayClient.shared.send(
                    credentials: credentials, conversationId: conversationId, turnId: turnId,
                    text: text, agent: agent.isEmpty ? nil : agent, model: model
                ) { [weak self] partial in
                    await MainActor.run {
                        guard let self, self.antigravityRelayGeneration[botId] == generation else { return }
                        self.enqueueChatPartial(botId: botId, message: SyncedMessage(id: replyId,
                            botId: botId, accountId: bot.activeAccountId, role: "bot",
                            text: partial, createdAt: createdAt))
                    }
                }
                guard self.antigravityRelayGeneration[botId] == generation else { return }
                self.pendingDeltas.removeValue(forKey: botId)
                self.appendOrUpdateMessage(botId: botId, message: SyncedMessage(id: replyId,
                    botId: botId, accountId: bot.activeAccountId, role: "bot", text: final,
                    createdAt: createdAt, delivery: final.isEmpty ? "failed" : "sent",
                    error: final.isEmpty ? "Relay returned an empty reply." : nil))
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                self.antigravityPendingByBotId.removeValue(forKey: botId)
                self.persistAntigravityPending()
                self.antigravityRelayStatusError = final.isEmpty ? "Relay returned an empty reply." : nil
            } catch is CancellationError {
                if self.antigravityRelayGeneration[botId] == generation {
                    self.flushPendingChatPartial(botId: botId)
                    self.scheduleAntigravityReconciliation(botId: botId)
                }
            } catch {
                guard self.antigravityRelayGeneration[botId] == generation else { return }
                self.flushPendingChatPartial(botId: botId)
                if case AntigravityRelayError.unauthorized = error { self.antigravityRelayAuthExpired = true }
                self.antigravityRelayStatusError = error.localizedDescription
                self.scheduleAntigravityReconciliation(botId: botId)
            }
            guard self.antigravityRelayGeneration[botId] == generation else { return }
            self.antigravityRelayTasks.removeValue(forKey: botId)
            self.typingByBotId[botId] = false
            self.flushCacheToDisk()
        }
        antigravityRelayTasks[botId] = task
    }
}
