import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
    public var canSendToRooms: Bool {
        hasStandaloneBots || signedInDirectCount > 0
    }

    public func isLocalRoomMemberReady(botId: String, platform: PlatformId?) -> Bool {
        if snapshot.bots.contains(where: { $0.id == botId && $0.isStandaloneWeb }) {
            return webRoomMembersEnabled && snapshot.bots.contains(where: {
                $0.id == botId && $0.platformId.supportsCollabRooms
            })
        }
        if let platform, isNativeDirectSignedIn(for: platform) {
            return true
        }
        return false
    }

    public func canSendToRoom(_ room: SyncedRoom) -> Bool {
        room.members.contains { member in
            isLocalRoomMemberReady(botId: member.botId, platform: member.platform)
        }
    }

    /// Users can always create on-device rooms with standalone Web Shell or native direct agents.
    public var canCreateRooms: Bool {
        true
    }

    /// Agents eligible for Collaboration Rooms:
    /// 1. Visible standalone Web Shell bots (Hark & pinned first) driven via `WebRoomDOMBridge`,
    ///    only while the experimental `webRoomMembersEnabled` switch is on
    /// 2. Signed-in on-device native direct bots
    public var eligibleRoomBots: [SyncedBot] {
        var result: [SyncedBot] = []
        var seen = Set<String>()
        let webBots = snapshot.bots
            .filter { $0.isStandaloneWeb && $0.platformId.supportsCollabRooms && !hiddenBotIds.contains($0.id) }
            .sorted { lhs, rhs in
                let lHark = lhs.platformId == .hark ? 2 : (lhs.pinned == true ? 1 : 0)
                let rHark = rhs.platformId == .hark ? 2 : (rhs.pinned == true ? 1 : 0)
                if lHark != rHark { return lHark > rHark }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        for bot in webBots where webRoomMembersEnabled {
            if seen.insert(bot.id).inserted {
                result.append(bot)
            }
        }
        for bot in snapshot.bots where !bot.isStandaloneWeb && isNativeDirectReady(for: bot) {
            if seen.insert(bot.id).inserted {
                result.append(bot)
            }
        }
        return result
    }

    public static func validateRoomCreation(
        title: String,
        goal: String,
        memberIds: [String],
        turnLimit: Int
    ) -> String? {
        var seen = Set<String>()
        for id in memberIds {
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty || !seen.insert(clean).inserted {
                return String(localized: "Each member can only be selected once.")
            }
        }
        if memberIds.count < CreateRoomRequest.minMembers || memberIds.count > CreateRoomRequest.maxMembers {
            return String.localizedStringWithFormat(
                String(localized: "Choose %lld–%lld members"),
                CreateRoomRequest.minMembers,
                CreateRoomRequest.maxMembers
            )
        }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).count > CreateRoomRequest.titleMaxChars {
            return String.localizedStringWithFormat(
                String(localized: "Room name must be at most %lld characters."),
                CreateRoomRequest.titleMaxChars
            )
        }
        if goal.trimmingCharacters(in: .whitespacesAndNewlines).count > CreateRoomRequest.goalMaxChars {
            return String.localizedStringWithFormat(
                String(localized: "Goal must be at most %lld characters."),
                CreateRoomRequest.goalMaxChars
            )
        }
        if turnLimit < CreateRoomRequest.minTurnLimit || turnLimit > CreateRoomRequest.maxTurnLimit {
            return String.localizedStringWithFormat(
                String(localized: "Turn limit must be between %lld and %lld."),
                CreateRoomRequest.minTurnLimit,
                CreateRoomRequest.maxTurnLimit
            )
        }
        return nil
    }

    @discardableResult
    public func createRoom(
        title: String,
        goal: String,
        memberIds: [String],
        mode: RoomReplyMode,
        turnLimit: Int,
        clientRequestId: String = RoomCreateRequestTracker.makeClientRequestId()
    ) async throws -> String {
        if let validationError = Self.validateRoomCreation(
            title: title,
            goal: goal,
            memberIds: memberIds,
            turnLimit: turnLimit
        ) {
            throw RoomCreationError(validationError)
        }

        let selectedBots = memberIds.compactMap { id in snapshot.bots.first(where: { $0.id == id }) }
        let allLocalReady = selectedBots.count == memberIds.count && selectedBots.allSatisfy { bot in
            (bot.isStandaloneWeb && bot.platformId.supportsCollabRooms) || isNativeDirectReady(for: bot)
        }
        guard allLocalReady else {
            throw RoomCreationError(
                String(
                    localized: "Room.Local.NeedTwoWebOrDirectAgents",
                    defaultValue: "Add at least two AI agents (e.g. Hark, Muse, Gemini, Dot, or Grok) to create a local collaboration room."
                )
            )
        }
        // In commander mode the first member picked leads the round.
        let leadBotId = mode == .commander ? selectedBots.first?.id : nil
        let members = selectedBots.map { bot in
            SyncedRoomMember(
                botId: bot.id,
                name: BotDisplayName.dedupe(bot.name),
                platformId: bot.platformId.rawValue,
                role: bot.id == leadBotId ? "coordinator" : "member",
                state: "idle",
                detail: nil
            )
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty
            ? LocalRoomOrchestrator.defaultRoomTitle(members: members)
            : trimmedTitle
        let roomId = LocalRoomOrchestrator.makeLocalRoomId()
        let now = Date().timeIntervalSince1970 * 1000
        let room = SyncedRoom(
            id: roomId,
            title: resolvedTitle,
            pinned: false,
            mode: mode.rawValue,
            coordinatorId: nil,
            goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
            isFinal: false,
            running: false,
            speaker: nil,
            turn: nil,
            turnLimit: turnLimit,
            error: nil,
            taskCounts: SyncedRoomTaskCounts(),
            members: members,
            tasks: [],
            messages: [],
            liveReply: nil,
            updatedAtMs: now
        )
        var rooms = snapshot.rooms ?? []
        rooms.insert(room, at: 0)
        snapshot.rooms = rooms
        saveCacheToDisk()
        return roomId
    }

    public func deleteLocalRoom(roomId: String) {
        stopRoom(roomId: roomId)
        snapshot.rooms?.removeAll { $0.id == roomId }
        localRoomSessionMap.removeValue(forKey: roomId)
        persistLocalRoomSessionMap()
        saveCacheToDisk()
    }

    /// Changes how the members of an on-device room answer. Applies from the next message.
    public func setLocalRoomMode(roomId: String, mode: RoomReplyMode) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              !room.running,
              room.mode != mode.rawValue else { return }
        let previous = RoomReplyMode(roomMode: room.mode)
        mutateRoom(roomId: roomId) { room in
            room.mode = mode.rawValue
            // A commander room stores its rounds (1-3) in the turn limit; relay needs more turns.
            if previous == .commander, mode == .auto {
                room.turnLimit = CreateRoomRequest.defaultTurnLimit
            }
            let leadBotId = mode == .commander ? room.members.first?.botId : nil
            room.members = room.members.map { member in
                SyncedRoomMember(
                    botId: member.botId,
                    name: member.name,
                    platformId: member.platformId,
                    role: member.botId == leadBotId ? "coordinator" : "member",
                    state: member.state,
                    detail: member.detail
                )
            }
        }
        saveCacheToDisk()
    }

    public func updateLocalRoomMemory(roomId: String, memory: RoomWorkingMemory) {
        guard snapshot.collaborationRooms.contains(where: { $0.id == roomId && $0.isLocalRoom }) else { return }
        let cleaned = RoomWorkingMemory(decisions: memory.decisions, constraints: memory.constraints,
                                        artifacts: memory.artifacts, promptBudget: memory.promptBudget)
        mutateRoom(roomId: roomId) { room in
            room.workingMemory = cleaned.isEmpty ? nil : cleaned
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        scheduleCacheSave()
    }

    public static let maxRoomTitleLength = 60

    /// Renames an on-device room. Empty or unchanged names are ignored.
    public func renameLocalRoom(roomId: String, to rawTitle: String) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }), room.isLocalRoom else { return }
        let title = String(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxRoomTitleLength))
        guard !title.isEmpty, title != room.title else { return }
        mutateRoom(roomId: roomId) { $0.title = title }
        saveCacheToDisk()
    }

    /// Agents that can still be added to this on-device room.
    public func addableRoomBots(roomId: String) -> [SyncedBot] {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              room.members.count < CreateRoomRequest.maxMembers else { return [] }
        let memberIds = Set(room.members.map(\.botId))
        return eligibleRoomBots.filter { bot in
            !memberIds.contains(bot.id) && (bot.isStandaloneWeb || isNativeDirectReady(for: bot))
        }
    }

    public func addLocalRoomMember(roomId: String, botId: String) {
        guard let bot = addableRoomBots(roomId: roomId).first(where: { $0.id == botId }) else { return }
        mutateRoom(roomId: roomId) { room in
            room.members.append(
                SyncedRoomMember(
                    botId: bot.id,
                    name: BotDisplayName.dedupe(bot.name),
                    platformId: bot.platformId.rawValue,
                    role: "member",
                    state: "idle",
                    detail: nil
                )
            )
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        saveCacheToDisk()
    }

    /// Removes a member from an idle on-device room, keeping at least the minimum member count.
    public func removeLocalRoomMember(roomId: String, botId: String) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              !room.running,
              room.members.count > CreateRoomRequest.minMembers,
              room.members.contains(where: { $0.botId == botId }) else { return }
        mutateRoom(roomId: roomId) { room in
            room.members.removeAll { $0.botId == botId }
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        localRoomSessionMap[roomId]?.removeValue(forKey: botId)
        persistLocalRoomSessionMap()
        saveCacheToDisk()
    }

    /// Asks one member again with the latest user message after its reply failed.
    public func retryRoomMember(roomId: String, botId: String) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              !room.running,
              let member = room.members.first(where: { $0.botId == botId }),
              let lastUserText = room.messages.last(where: { $0.isUser })?.text else { return }
        Task { await sendLocalRoomMessage(roomId: roomId, text: lastUserText, retryMember: member) }
    }

    /// Stops one member's reply without ending the round for the others. The text received
    /// so far is kept. Relies on the member's client honouring task cancellation.
    public func stopRoomMember(roomId: String, botId: String) {
        let key = Self.roomMemberKey(roomId: roomId, botId: botId)
        guard let task = localRoomMemberTasks[key] else { return }
        stoppedRoomMemberKeys.insert(key)
        task.cancel()
        if let replyId = localRoomMemberReplyIds[key] {
            finishStoppedRoomMember(roomId: roomId, botId: botId, replyId: replyId)
        }
    }

     static func roomMemberKey(roomId: String, botId: String) -> String {
        roomId + "|" + botId
    }

     func isRoomMemberStopped(roomId: String, botId: String) -> Bool {
        stoppedRoomMemberKeys.contains(Self.roomMemberKey(roomId: roomId, botId: botId))
    }

    /// True once for a member that was stopped individually; its late result must be ignored.
     func consumeRoomMemberStop(roomId: String, botId: String) -> Bool {
        stoppedRoomMemberKeys.remove(Self.roomMemberKey(roomId: roomId, botId: botId)) != nil
    }

     func finishStoppedRoomMember(roomId: String, botId: String, replyId: String) {
        flushRoomPartials()
        mutateRoom(roomId: roomId) { room in
            if let live = room.liveReply, live.id == replyId {
                room.liveReply = nil
                if !live.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    var kept = live
                    kept.delivery = "sent"
                    room.messages.append(kept)
                }
            }
            if let idx = room.messages.firstIndex(where: { $0.id == replyId }) {
                if room.messages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    room.messages.remove(at: idx)
                } else {
                    room.messages[idx].delivery = "sent"
                }
            }
            if let memberIdx = room.members.firstIndex(where: { $0.botId == botId }) {
                room.members[memberIdx].state = "idle"
                room.members[memberIdx].detail = nil
            }
        }
        scheduleCacheSave()
    }

    /// Runs one member's turn as its own task so it can be stopped on its own.
     func runRoomMemberTurn(
        roomId: String,
        botId: String,
        replyId: String,
        _ operation: @escaping @Sendable () async throws -> LocalRoomMemberReply
    ) async throws -> LocalRoomMemberReply {
        let key = Self.roomMemberKey(roomId: roomId, botId: botId)
        stoppedRoomMemberKeys.remove(key)
        let task = Task { try await operation() }
        localRoomMemberTasks[key] = task
        localRoomMemberReplyIds[key] = replyId
        defer {
            localRoomMemberTasks.removeValue(forKey: key)
            localRoomMemberReplyIds.removeValue(forKey: key)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func clearLocalRoomMessages(roomId: String) {
        stopRoom(roomId: roomId)
        mutateRoom(roomId: roomId) { room in
            room.messages = []
            room.liveReply = nil
            room.error = nil
            room.turn = nil
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        localRoomSessionMap.removeValue(forKey: roomId)
        persistLocalRoomSessionMap()
        saveCacheToDisk()
    }

    public func sendRoomMessage(roomId: String, text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard snapshot.collaborationRooms.contains(where: { $0.id == roomId }) else { return }
        await sendLocalRoomMessage(roomId: roomId, text: trimmed)
    }

    public func stopRoom(roomId: String) {
        bumpLocalRoomGeneration(for: roomId)
        discardPendingRoomPartials(roomId: roomId)
        if let task = localRoomTasks.removeValue(forKey: roomId) {
            task.cancel()
        }
        mutateRoom(roomId: roomId) { room in
            room.running = false
            room.speaker = nil
            room.liveReply = nil
            room.messages.removeAll {
                $0.delivery == "sending" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            for idx in room.messages.indices where room.messages[idx].delivery == "sending" {
                room.messages[idx].delivery = "sent"
            }
            for idx in room.members.indices {
                if room.members[idx].state == "working" || room.members[idx].state == "waiting" {
                    room.members[idx].state = "idle"
                    room.members[idx].detail = nil
                }
            }
        }
        scheduleCacheSave()
    }

    @discardableResult
     func bumpLocalRoomGeneration(for roomId: String) -> UInt64 {
        let next = (localRoomGeneration[roomId] ?? 0) &+ 1
        localRoomGeneration[roomId] = next
        return next
    }

     func persistLocalRoomSessionMap() {
        if let data = try? JSONEncoder().encode(localRoomSessionMap) {
            UserDefaults.standard.set(data, forKey: LocalRoomOrchestrator.sessionMapDefaultsKey)
        }
    }

     func buildLocalRoomDirectContext(roomId: String) -> LocalRoomDirectContext {
        var singleChatDotRoomIds = Set<String>()
        for bot in snapshot.bots where bot.platformId == .dot && !bot.isStandaloneWeb {
            if let sid = bot.activeSessionId, !sid.isEmpty {
                singleChatDotRoomIds.insert(sid)
            }
        }
        if let primaryRoomId = DotDirectProtocol.selectDotProfile(from: dotProfiles)?.messagingRoomId,
           !primaryRoomId.isEmpty {
            singleChatDotRoomIds.insert(primaryRoomId)
        }
        let singleChatDotThreadIds = Set(dotNativeThreadByBotId.values.filter { !$0.isEmpty })
        return LocalRoomDirectContext(
            geminiCredentials: geminiWebDirectCredentials,
            geminiModel: selectedGeminiWebModel,
            cueCredentials: cueDirectCredentials,
            cueSessions: Dictionary(uniqueKeysWithValues: snapshot.bots.compactMap { bot in
                guard isCueDirectActive(for: bot), let sessionId = bot.activeSessionId else { return nil }
                return (bot.id, sessionId)
            }),
            antigravityCredentials: antigravityRelayCredentials,
            antigravityAgent: antigravityRelayAgent.isEmpty ? nil : antigravityRelayAgent,
            antigravityRoomModels: Dictionary(uniqueKeysWithValues:
                (snapshot.collaborationRooms.first(where: { $0.id == roomId })?.members ?? [])
                    .filter { $0.platform == .antigravity }
                    .map { ($0.botId, antigravityRoomModel(roomId: roomId, botId: $0.botId)) }),
            dotCredentials: dotDirectCredentials,
            // Group use always runs on a native Dot thread, so it never creates an extra Dot
            // profile in the account or writes into the single-chat Dot room.
            dotModelId: selectedDotModelId.isEmpty ? DotDirectProtocol.defaultNativeModel : selectedDotModelId,
            dotProfile: nil,
            excludedDotRoomIds: singleChatDotRoomIds,
            excludedDotThreadIds: singleChatDotThreadIds,
            museCredentials: museDirectCredentials,
            harkCredentials: harkDirectCredentials
        )
    }

     func mutateRoom(roomId: String, _ mutate: (inout SyncedRoom) -> Void) {
        guard var currentRooms = snapshot.rooms,
              let idx = currentRooms.firstIndex(where: { $0.id == roomId }) else { return }
        var room = currentRooms[idx]
        mutate(&room)
        currentRooms[idx] = room
        snapshot.rooms = currentRooms
    }

     func setRoomMemberState(roomId: String, botId: String, state: String, detail: String? = nil) {
        mutateRoom(roomId: roomId) { room in
            if let mIdx = room.members.firstIndex(where: { $0.botId == botId }) {
                room.members[mIdx].state = state
                room.members[mIdx].detail = detail
            }
        }
    }

     func sendLocalRoomMessage(
        roomId: String,
        text: String,
        retryMember: SyncedRoomMember? = nil
    ) async {
        guard let initialRoom = snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
        let generation = bumpLocalRoomGeneration(for: roomId)
        localRoomTasks.removeValue(forKey: roomId)?.cancel()

        let now = Date().timeIntervalSince1970 * 1000
        let userMsg = SyncedRoomMessage(
            id: "ios_room_user_\(UUID().uuidString.lowercased().prefix(12))",
            author: "User",
            text: text,
            createdAt: now,
            delivery: "sent"
        )
        mutateRoom(roomId: roomId) { room in
            if let retryMember {
                room.messages.removeAll { $0.authorBotId == retryMember.botId && $0.delivery == "failed" }
            } else {
                room.messages.append(userMsg)
            }
            room.error = nil
            room.running = true
            room.turn = 0
            room.liveReply = nil
            room.updatedAtMs = now
            for idx in room.members.indices {
                room.members[idx].state = "idle"
                room.members[idx].detail = nil
            }
        }
        scheduleCacheSave()

        let plan: (targets: [SyncedRoomMember], runConcurrently: Bool)
        if let retryMember {
            plan = (targets: [retryMember], runConcurrently: false)
        } else {
            plan = LocalRoomOrchestrator.initialSpeakerPlan(
                text: text,
                mode: initialRoom.mode,
                members: initialRoom.members
            )
        }
        guard !plan.targets.isEmpty else {
            mutateRoom(roomId: roomId) { room in
                room.running = false
            }
            return
        }

        let context = buildLocalRoomDirectContext(roomId: roomId)
        let webMembersEnabled = webRoomMembersEnabled
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    guard let self, (self.localRoomGeneration[roomId] ?? 0) == generation else { return }
                    self.discardPendingRoomPartials(roomId: roomId)
                    self.mutateRoom(roomId: roomId) { room in
                        room.running = false
                        room.speaker = nil
                        room.liveReply = nil
                        for idx in room.members.indices {
                            if room.members[idx].state == "working" || room.members[idx].state == "waiting" {
                                room.members[idx].state = "idle"
                            }
                        }
                    }
                    self.localRoomTasks.removeValue(forKey: roomId)
                    self.scheduleCacheSave()
                }
            }

            let roomMode = RoomReplyMode(roomMode: initialRoom.mode)
            if retryMember == nil, plan.targets.count > 1, roomMode == .review {
                await self.runReviewRound(
                    roomId: roomId,
                    generation: generation,
                    question: text,
                    targets: plan.targets,
                    priorHistory: initialRoom.messages,
                    context: context,
                    webMembersEnabled: webMembersEnabled
                )
                return
            }
            if retryMember == nil, plan.targets.count > 1, roomMode == .commander {
                await self.runCommanderRound(
                    roomId: roomId,
                    generation: generation,
                    question: text,
                    targets: plan.targets,
                    priorHistory: initialRoom.messages,
                    coordinatorId: initialRoom.coordinatorId,
                    turnLimit: initialRoom.turnLimit,
                    context: context,
                    webMembersEnabled: webMembersEnabled
                )
                return
            }

            if plan.runConcurrently {
                // Manual / parallel fan-out: invoke all target members simultaneously.
                guard let roomSnap = self.snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
                let baseHistory = roomSnap.messages
                await self.ensureHarkRoomProjects(roomId: roomId, roomTitle: roomSnap.title, members: plan.targets)
                let speakerNames = plan.targets.map(\.name).joined(separator: ", ")
                self.mutateRoom(roomId: roomId) { room in
                    room.speaker = speakerNames
                    room.turn = 1
                    for target in plan.targets {
                        if let mIdx = room.members.firstIndex(where: { $0.botId == target.botId }) {
                            room.members[mIdx].state = "working"
                        }
                    }
                }

                struct ParallelRoomWorkItem: Sendable {
                    let member: SyncedRoomMember
                    let webBot: SyncedBot?
                    let existingSid: String?
                    let prompt: String
                    let replyId: String
                    let startTs: Double
                }
                var workItems: [ParallelRoomWorkItem] = []
                for member in plan.targets {
                    let webBot = self.snapshot.bots.first { $0.id == member.botId && $0.isStandaloneWeb }
                    let existingSid = self.localRoomSessionId(roomId: roomId, member: member)
                    let prompt = LocalRoomOrchestrator.buildMemberPrompt(
                        room: roomSnap,
                        member: member,
                        history: baseHistory,
                        triggerText: text,
                        isFollowUpRelay: false
                    )
                    let replyId = "ios_room_bot_\(UUID().uuidString.lowercased().prefix(12))"
                    let startTs = Date().timeIntervalSince1970 * 1000
                    let placeholder = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: "",
                        createdAt: startTs,
                        delivery: "sending"
                    )
                    self.upsertRoomMessage(roomId: roomId, message: placeholder)
                    workItems.append(
                        ParallelRoomWorkItem(
                            member: member,
                            webBot: webBot,
                            existingSid: existingSid,
                            prompt: prompt,
                            replyId: replyId,
                            startTs: startTs
                        )
                    )
                }

                await withTaskGroup(of: Void.self) { group in
                    for item in workItems {
                        let member = item.member
                        let webBot = item.webBot
                        let existingSid = item.existingSid
                        let prompt = item.prompt
                        let replyId = item.replyId
                        let startTs = item.startTs

                        group.addTask { [weak self] in
                            guard let self else { return }
                            do {
                                let reply = try await self.runRoomMemberTurn(
                                    roomId: roomId,
                                    botId: member.botId,
                                    replyId: replyId
                                ) {
                                    try await Self.invokeLocalRoomMember(
                                        member: member,
                                        webBot: webBot,
                                        prompt: prompt,
                                        existingSessionId: existingSid,
                                        context: context,
                                        webMembersEnabled: webMembersEnabled
                                    ) { partial in
                                        await MainActor.run {
                                            guard (self.localRoomGeneration[roomId] ?? 0) == generation,
                                                  !self.isRoomMemberStopped(roomId: roomId, botId: member.botId) else { return }
                                            let live = SyncedRoomMessage(
                                                id: replyId,
                                                author: member.name,
                                                authorBotId: member.botId,
                                                text: partial,
                                                createdAt: startTs,
                                                delivery: "sending"
                                            )
                                            self.enqueueRoomPartial(roomId: roomId, message: live)
                                        }
                                    }
                                }
                                await MainActor.run {
                                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { return }
                                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { return }
                                    if let sid = reply.updatedSessionId, !sid.isEmpty {
                                        var map = self.localRoomSessionMap[roomId] ?? [:]
                                        map[member.botId] = sid
                                        self.localRoomSessionMap[roomId] = map
                                        self.persistLocalRoomSessionMap()
                                    }
                                    let finalMsg = SyncedRoomMessage(
                                        id: replyId,
                                        author: member.name,
                                        authorBotId: member.botId,
                                        text: reply.text,
                                        createdAt: Date().timeIntervalSince1970 * 1000,
                                        media: reply.media.isEmpty ? nil : reply.media,
                                        delivery: "sent"
                                    )
                                    self.upsertRoomMessage(roomId: roomId, message: finalMsg)
                                    self.setRoomMemberState(roomId: roomId, botId: member.botId, state: "done")
                                    self.mutateRoom(roomId: roomId) { $0.updatedAtMs = Date().timeIntervalSince1970 * 1000 }
                                    self.scheduleCacheSave()
                                }
                            } catch is CancellationError {
                                await MainActor.run {
                                    _ = self.consumeRoomMemberStop(roomId: roomId, botId: member.botId)
                                    self.setRoomMemberState(roomId: roomId, botId: member.botId, state: "idle")
                                }
                            } catch {
                                await MainActor.run {
                                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { return }
                                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { return }
                                    let errMsg = SyncedRoomMessage(
                                        id: replyId,
                                        author: member.name,
                                        authorBotId: member.botId,
                                        text: "",
                                        createdAt: startTs,
                                        delivery: "failed",
                                        error: error.localizedDescription
                                    )
                                    self.upsertRoomMessage(roomId: roomId, message: errMsg)
                                    self.setRoomMemberState(roomId: roomId, botId: member.botId, state: "failed", detail: error.localizedDescription)
                                }
                            }
                        }
                    }
                }
                return
            }

            // Sequential / Auto Collaboration Relay mode: each member sees prior replies and can @mention teammates.
            var queue: [(member: SyncedRoomMember, isRelay: Bool)] = plan.targets.map { ($0, false) }
            for item in queue {
                self.setRoomMemberState(roomId: roomId, botId: item.member.botId, state: "waiting")
            }

            var completedTurns = 0
            let turnLimit = max(1, initialRoom.turnLimit)

            while !queue.isEmpty && completedTurns < turnLimit {
                if Task.isCancelled { break }
                guard (self.localRoomGeneration[roomId] ?? 0) == generation else { break }

                let nextItem = queue.removeFirst()
                let member = nextItem.member
                completedTurns += 1

                guard let currentRoom = self.snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { break }
                let replyId = "ios_room_bot_\(UUID().uuidString.lowercased().prefix(12))"
                let startTs = Date().timeIntervalSince1970 * 1000

                self.mutateRoom(roomId: roomId) { room in
                    room.speaker = member.name
                    room.turn = completedTurns
                    room.liveReply = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: "",
                        createdAt: startTs
                    )
                    if let mIdx = room.members.firstIndex(where: { $0.botId == member.botId }) {
                        room.members[mIdx].state = "working"
                        room.members[mIdx].detail = nil
                    }
                }

                let webBot = self.snapshot.bots.first { $0.id == member.botId && $0.isStandaloneWeb }
                await self.ensureHarkRoomProjects(roomId: roomId, roomTitle: currentRoom.title, members: [member])
                let existingSid = self.localRoomSessionId(roomId: roomId, member: member)
                let prompt = LocalRoomOrchestrator.buildMemberPrompt(
                    room: currentRoom,
                    member: member,
                    history: currentRoom.messages,
                    triggerText: text,
                    isFollowUpRelay: nextItem.isRelay
                )

                do {
                    let reply = try await self.runRoomMemberTurn(
                        roomId: roomId,
                        botId: member.botId,
                        replyId: replyId
                    ) {
                        try await Self.invokeLocalRoomMember(
                            member: member,
                            webBot: webBot,
                            prompt: prompt,
                            existingSessionId: existingSid,
                            context: context,
                            webMembersEnabled: webMembersEnabled
                        ) { partial in
                            await MainActor.run {
                                guard (self.localRoomGeneration[roomId] ?? 0) == generation,
                                      !self.isRoomMemberStopped(roomId: roomId, botId: member.botId) else { return }
                                self.enqueueRoomPartial(
                                    roomId: roomId,
                                    message: SyncedRoomMessage(
                                        id: replyId,
                                        author: member.name,
                                        authorBotId: member.botId,
                                        text: partial,
                                        createdAt: startTs
                                    ),
                                    asLiveReply: true
                                )
                            }
                        }
                    }

                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { break }
                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { continue }
                    if let sid = reply.updatedSessionId, !sid.isEmpty {
                        var map = self.localRoomSessionMap[roomId] ?? [:]
                        map[member.botId] = sid
                        self.localRoomSessionMap[roomId] = map
                        self.persistLocalRoomSessionMap()
                    }

                    let relayTargets = currentRoom.mode == "auto"
                        ? LocalRoomOrchestrator.nextRelayTargets(
                            replyText: reply.text,
                            speakerBotId: member.botId,
                            members: currentRoom.members,
                            completedTurns: completedTurns,
                            turnLimit: turnLimit
                        )
                        : []

                    let finalMsg = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: reply.text,
                        createdAt: Date().timeIntervalSince1970 * 1000,
                        handoffBotIds: relayTargets.isEmpty ? nil : relayTargets.map(\.botId),
                        media: reply.media.isEmpty ? nil : reply.media,
                        delivery: "sent"
                    )
                    self.pendingRoomLiveReplies.removeValue(forKey: roomId)
                    self.mutateRoom(roomId: roomId) { room in
                        room.liveReply = nil
                        room.messages.append(finalMsg)
                        room.updatedAtMs = Date().timeIntervalSince1970 * 1000
                        if let mIdx = room.members.firstIndex(where: { $0.botId == member.botId }) {
                            room.members[mIdx].state = "done"
                        }
                    }
                    self.scheduleCacheSave()

                    for target in relayTargets {
                        if !queue.contains(where: { $0.member.botId == target.botId }) {
                            queue.append((target, true))
                            self.setRoomMemberState(roomId: roomId, botId: target.botId, state: "waiting")
                        }
                    }
                } catch is CancellationError {
                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { continue }
                    break
                } catch {
                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { break }
                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { continue }
                    let errMsg = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: "",
                        createdAt: startTs,
                        delivery: "failed",
                        error: error.localizedDescription
                    )
                    self.pendingRoomLiveReplies.removeValue(forKey: roomId)
                    self.mutateRoom(roomId: roomId) { room in
                        room.liveReply = nil
                        room.messages.append(errMsg)
                        if let mIdx = room.members.firstIndex(where: { $0.botId == member.botId }) {
                            room.members[mIdx].state = "failed"
                            room.members[mIdx].detail = error.localizedDescription
                        }
                    }
                }
            }
        }
        localRoomTasks[roomId] = task
    }

}
