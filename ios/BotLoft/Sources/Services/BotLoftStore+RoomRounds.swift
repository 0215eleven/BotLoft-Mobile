import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
    // MARK: - Staged Room Rounds (Peer Review, Commander)

     enum StagedTurnOutcome: Sendable {
        case finished(String)
        case failed(String)
        case stopped
    }

     func isRoomRoundCurrent(roomId: String, generation: UInt64) -> Bool {
        !Task.isCancelled && (localRoomGeneration[roomId] ?? 0) == generation
    }

     func postRoomNotice(roomId: String, text: String) {
        upsertRoomMessage(
            roomId: roomId,
            message: SyncedRoomMessage(
                id: "ios_room_notice_\(UUID().uuidString.lowercased().prefix(12))",
                author: "BotLoft",
                text: text,
                createdAt: Date().timeIntervalSince1970 * 1000,
                notice: true
            )
        )
        scheduleCacheSave()
    }

    /// Runs one member's turn with a ready-made prompt, streaming into its own bubble.
    /// A failure is shown on that bubble and reported back, so the round can go on without it.
     func runStagedRoomTurn(
        roomId: String,
        generation: UInt64,
        member: SyncedRoomMember,
        prompt: String,
        context: LocalRoomDirectContext,
        webMembersEnabled: Bool
    ) async -> StagedTurnOutcome {
        guard isRoomRoundCurrent(roomId: roomId, generation: generation),
              let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return .stopped }
        await ensureHarkRoomProjects(roomId: roomId, roomTitle: room.title, members: [member])
        guard isRoomRoundCurrent(roomId: roomId, generation: generation) else { return .stopped }

        let webBot = snapshot.bots.first { $0.id == member.botId && $0.isStandaloneWeb }
        let existingSid = localRoomSessionId(roomId: roomId, member: member)
        let replyId = "ios_room_bot_\(UUID().uuidString.lowercased().prefix(12))"
        let startTs = Date().timeIntervalSince1970 * 1000
        upsertRoomMessage(
            roomId: roomId,
            message: SyncedRoomMessage(
                id: replyId,
                author: member.name,
                authorBotId: member.botId,
                text: "",
                createdAt: startTs,
                delivery: "sending"
            )
        )
        setRoomMemberState(roomId: roomId, botId: member.botId, state: "working")

        do {
            let reply = try await runRoomMemberTurn(roomId: roomId, botId: member.botId, replyId: replyId) {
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
                                createdAt: startTs,
                                delivery: "sending"
                            )
                        )
                    }
                }
            }
            guard (localRoomGeneration[roomId] ?? 0) == generation else { return .stopped }
            if consumeRoomMemberStop(roomId: roomId, botId: member.botId) { return .stopped }
            if let sid = reply.updatedSessionId, !sid.isEmpty {
                var map = localRoomSessionMap[roomId] ?? [:]
                map[member.botId] = sid
                localRoomSessionMap[roomId] = map
                persistLocalRoomSessionMap()
            }
            let finishedAt = Date().timeIntervalSince1970 * 1000
            upsertRoomMessage(
                roomId: roomId,
                message: SyncedRoomMessage(
                    id: replyId,
                    author: member.name,
                    authorBotId: member.botId,
                    text: reply.text,
                    createdAt: finishedAt,
                    media: reply.media.isEmpty ? nil : reply.media,
                    delivery: "sent"
                )
            )
            setRoomMemberState(roomId: roomId, botId: member.botId, state: "done")
            mutateRoom(roomId: roomId) { $0.updatedAtMs = finishedAt }
            scheduleCacheSave()
            return .finished(reply.text)
        } catch is CancellationError {
            _ = consumeRoomMemberStop(roomId: roomId, botId: member.botId)
            setRoomMemberState(roomId: roomId, botId: member.botId, state: "idle")
            return .stopped
        } catch {
            guard (localRoomGeneration[roomId] ?? 0) == generation else { return .stopped }
            if consumeRoomMemberStop(roomId: roomId, botId: member.botId) { return .stopped }
            let reason = error.localizedDescription
            upsertRoomMessage(
                roomId: roomId,
                message: SyncedRoomMessage(
                    id: replyId,
                    author: member.name,
                    authorBotId: member.botId,
                    text: "",
                    createdAt: startTs,
                    delivery: "failed",
                    error: reason
                )
            )
            setRoomMemberState(roomId: roomId, botId: member.botId, state: "failed", detail: reason)
            return .failed(reason)
        }
    }

    /// Runs several members at the same time, each with its own prompt.
     func runStagedTurnsInParallel(
        roomId: String,
        generation: UInt64,
        items: [(member: SyncedRoomMember, prompt: String)],
        context: LocalRoomDirectContext,
        webMembersEnabled: Bool
    ) async -> [String: StagedTurnOutcome] {
        let speakerNames = items.map { $0.member.name }.joined(separator: ", ")
        mutateRoom(roomId: roomId) { $0.speaker = speakerNames }
        return await withTaskGroup(
            of: (String, StagedTurnOutcome).self,
            returning: [String: StagedTurnOutcome].self
        ) { group in
            for item in items {
                let member = item.member
                let prompt = item.prompt
                group.addTask { [weak self] in
                    guard let self else { return (member.botId, StagedTurnOutcome.stopped) }
                    let outcome = await self.runStagedRoomTurn(
                        roomId: roomId,
                        generation: generation,
                        member: member,
                        prompt: prompt,
                        context: context,
                        webMembersEnabled: webMembersEnabled
                    )
                    return (member.botId, outcome)
                }
            }
            var outcomes: [String: StagedTurnOutcome] = [:]
            for await (botId, outcome) in group {
                outcomes[botId] = outcome
            }
            return outcomes
        }
    }

    /// Peer review: the first member drafts, the ones between review, the last writes the
    /// final answer. A member that fails is skipped and the others carry on.
     func runReviewRound(
        roomId: String,
        generation: UInt64,
        question: String,
        targets: [SyncedRoomMember],
        priorHistory: [SyncedRoomMessage],
        context: LocalRoomDirectContext,
        webMembersEnabled: Bool
    ) async {
        for target in targets {
            setRoomMemberState(roomId: roomId, botId: target.botId, state: "waiting")
        }
        var completed: [LocalRoomOrchestrator.StageOutput] = []
        for (index, member) in targets.enumerated() {
            guard isRoomRoundCurrent(roomId: roomId, generation: generation),
                  let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
            mutateRoom(roomId: roomId) { current in
                current.speaker = member.name
                current.turn = index + 1
            }
            let instruction = LocalRoomOrchestrator.buildReviewInstruction(
                stage: LocalRoomOrchestrator.reviewStage(index: index, count: targets.count),
                completed: completed,
                isHark: member.platform == .hark
            )
            let prompt = LocalRoomOrchestrator.buildStagedPrompt(
                room: room,
                member: member,
                history: priorHistory,
                question: question,
                instruction: instruction
            )
            let outcome = await runStagedRoomTurn(
                roomId: roomId,
                generation: generation,
                member: member,
                prompt: prompt,
                context: context,
                webMembersEnabled: webMembersEnabled
            )
            switch outcome {
            case .finished(let text):
                completed.append(LocalRoomOrchestrator.StageOutput(author: member.name, text: text))
            case .failed:
                if index < targets.count - 1, isRoomRoundCurrent(roomId: roomId, generation: generation) {
                    postRoomNotice(
                        roomId: roomId,
                        text: String.localizedStringWithFormat(
                            String(
                                localized: "Room.Mode.SkippedMember",
                                defaultValue: "%@ could not finish and was skipped. The others continue."
                            ),
                            member.name
                        )
                    )
                }
            case .stopped:
                break
            }
        }
    }

    /// Commander: one member splits the goal into tasks, the others work on them at the same
    /// time, and the commander sums up. It may assign follow-up tasks for up to three rounds.
     func runCommanderRound(
        roomId: String,
        generation: UInt64,
        question: String,
        targets: [SyncedRoomMember],
        priorHistory: [SyncedRoomMessage],
        coordinatorId: String?,
        turnLimit: Int,
        context: LocalRoomDirectContext,
        webMembersEnabled: Bool
    ) async {
        guard let commander = LocalRoomOrchestrator.resolveCommander(
            coordinatorId: coordinatorId,
            targets: targets
        ) else { return }
        let workers = targets.filter { $0.botId != commander.botId }
        let maxRounds = LocalRoomOrchestrator.commanderRounds(turnLimit: turnLimit)
        for target in targets {
            setRoomMemberState(roomId: roomId, botId: target.botId, state: "waiting")
        }

        var round = 1
        var hasWorkerResults = false
        var instruction = LocalRoomOrchestrator.buildCommanderInstruction(
            round: round,
            maxRounds: maxRounds,
            goal: question,
            workers: workers,
            commander: commander
        )

        while true {
            guard isRoomRoundCurrent(roomId: roomId, generation: generation),
                  let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
            mutateRoom(roomId: roomId) { current in
                current.speaker = commander.name
                current.turn = round
            }
            let commanderPrompt = LocalRoomOrchestrator.buildStagedPrompt(
                room: room,
                member: commander,
                history: priorHistory,
                question: nil,
                instruction: instruction
            )
            let commanderOutcome = await runStagedRoomTurn(
                roomId: roomId,
                generation: generation,
                member: commander,
                prompt: commanderPrompt,
                context: context,
                webMembersEnabled: webMembersEnabled
            )
            guard case .finished(let commanderText) = commanderOutcome else {
                // The commander could not plan: the others answer the question themselves
                // instead of the room staying silent.
                if case .failed = commanderOutcome,
                   !hasWorkerResults,
                   isRoomRoundCurrent(roomId: roomId, generation: generation) {
                    postRoomNotice(
                        roomId: roomId,
                        text: String.localizedStringWithFormat(
                            String(
                                localized: "Room.Mode.CommanderFailed",
                                defaultValue: "%@ could not plan the work, so the others answer directly."
                            ),
                            commander.name
                        )
                    )
                    let directItems = workers.map { worker in
                        (
                            member: worker,
                            prompt: LocalRoomOrchestrator.buildMemberPrompt(
                                room: room,
                                member: worker,
                                history: priorHistory,
                                triggerText: question,
                                isFollowUpRelay: false
                            )
                        )
                    }
                    _ = await runStagedTurnsInParallel(
                        roomId: roomId,
                        generation: generation,
                        items: directItems,
                        context: context,
                        webMembersEnabled: webMembersEnabled
                    )
                }
                return
            }

            if hasWorkerResults {
                // This reply followed a round of results; once the rounds are used up it is final.
                if round >= maxRounds { return }
                round += 1
            }
            guard case .dispatch(_, let tasks) = LocalRoomOrchestrator.parseCommanderPlan(
                reply: commanderText,
                workers: workers
            ) else { return }

            var items: [(member: SyncedRoomMember, prompt: String)] = []
            for task in tasks {
                guard let worker = workers.first(where: { $0.botId == task.botId }) else { continue }
                let workerInstruction = LocalRoomOrchestrator.buildWorkerInstruction(
                    goal: question,
                    subtask: task.instruction,
                    isHark: worker.platform == .hark
                )
                items.append(
                    (
                        member: worker,
                        prompt: LocalRoomOrchestrator.buildStagedPrompt(
                            room: room,
                            member: worker,
                            history: priorHistory,
                            question: nil,
                            instruction: workerInstruction
                        )
                    )
                )
            }
            guard !items.isEmpty else { return }

            let outcomes = await runStagedTurnsInParallel(
                roomId: roomId,
                generation: generation,
                items: items,
                context: context,
                webMembersEnabled: webMembersEnabled
            )
            guard isRoomRoundCurrent(roomId: roomId, generation: generation) else { return }

            let results = items.map { item -> LocalRoomOrchestrator.CommanderResult in
                switch outcomes[item.member.botId] {
                case .finished(let text)?:
                    return LocalRoomOrchestrator.CommanderResult(name: item.member.name, text: text)
                case .failed(let reason)?:
                    return LocalRoomOrchestrator.CommanderResult(name: item.member.name, text: nil, error: reason)
                default:
                    return LocalRoomOrchestrator.CommanderResult(name: item.member.name, text: nil)
                }
            }
            guard results.contains(where: { $0.text != nil }) else {
                postRoomNotice(
                    roomId: roomId,
                    text: String(
                        localized: "Room.Mode.NoWorkerResults",
                        defaultValue: "No member finished its task, so there is nothing to sum up."
                    )
                )
                return
            }
            hasWorkerResults = true
            instruction = LocalRoomOrchestrator.buildCommanderSynthesisInstruction(
                round: round,
                maxRounds: maxRounds,
                goal: question,
                results: results,
                isHark: commander.platform == .hark
            )
        }
    }

     nonisolated static func invokeLocalRoomMember(
        member: SyncedRoomMember,
        webBot: SyncedBot?,
        prompt: String,
        existingSessionId: String?,
        context: LocalRoomDirectContext,
        webMembersEnabled: Bool,
        onPartialText: @escaping @Sendable (String) async -> Void
    ) async throws -> LocalRoomMemberReply {
        if let webBot, webBot.isStandaloneWeb {
            guard webMembersEnabled else {
                throw LocalRoomError.webMembersDisabled(member.name)
            }
            return try await WebRoomDOMBridge.shared.sendAndStream(
                bot: webBot,
                prompt: prompt,
                timeoutSeconds: Self.webRoomReplyTimeoutSeconds,
                onPartialText: onPartialText
            )
        }
        return try await LocalRoomOrchestrator.invokeDirectMember(
            member: member,
            prompt: prompt,
            existingSessionId: existingSessionId,
            context: context,
            allowHarkMainConversation: false,
            onPartialText: onPartialText
        )
    }

    /// Web session members can take minutes to finish (Hark especially), so rooms wait 5 minutes.
     nonisolated static let webRoomReplyTimeoutSeconds: TimeInterval = 300

    /// Session a member last used in this room. Rooms created before group use moved to native
    /// Dot threads may still hold a Dot messaging room id, which is not a valid thread id.
     func localRoomSessionId(roomId: String, member: SyncedRoomMember) -> String? {
        guard let sessionId = localRoomSessionMap[roomId]?[member.botId], !sessionId.isEmpty else { return nil }
        if member.platform == .dot, dotProfiles.contains(where: { $0.messagingRoomId == sessionId }) {
            return nil
        }
        return sessionId
    }

    /// Gives each native Hark member its own Hark project per room, so room turns never land
    /// in the user's main Hark conversation.
     func ensureHarkRoomProjects(roomId: String, roomTitle: String, members: [SyncedRoomMember]) async {
        guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else { return }
        for member in members where member.platform == .hark {
            if snapshot.bots.contains(where: { $0.id == member.botId && $0.isStandaloneWeb }) { continue }
            if let existing = localRoomSessionMap[roomId]?[member.botId], !existing.isEmpty { continue }
            let prefix = String(localized: "Room.Hark.ProjectPrefix", defaultValue: "Room")
            let title = prefix + " · " + String(roomTitle.prefix(20))
            guard let projectId = try? await HarkDirectClient.shared.createProject(
                credentials: credentials,
                title: title
            ), !projectId.isEmpty else { continue }
            var map = localRoomSessionMap[roomId] ?? [:]
            map[member.botId] = projectId
            localRoomSessionMap[roomId] = map
            persistLocalRoomSessionMap()
        }
    }

    /// Queues a streamed partial for a room and commits all queued partials together at ~30Hz,
    /// so several members streaming at once cause one snapshot write instead of one per chunk.
     func enqueueRoomPartial(roomId: String, message: SyncedRoomMessage, asLiveReply: Bool = false) {
        if asLiveReply {
            pendingRoomLiveReplies[roomId] = message
        } else {
            pendingRoomMessagePartials[roomId, default: [:]][message.id] = message
        }
        guard roomPartialFlushTask == nil else { return }
        roomPartialFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushRoomPartials()
        }
    }

     func flushRoomPartials() {
        roomPartialFlushTask = nil
        let messagePartials = pendingRoomMessagePartials
        let liveReplies = pendingRoomLiveReplies
        pendingRoomMessagePartials.removeAll(keepingCapacity: true)
        pendingRoomLiveReplies.removeAll(keepingCapacity: true)
        guard !messagePartials.isEmpty || !liveReplies.isEmpty, var rooms = snapshot.rooms else { return }
        var changed = false
        for roomIdx in rooms.indices {
            let roomId = rooms[roomIdx].id
            if let live = liveReplies[roomId] {
                rooms[roomIdx].liveReply = live
                changed = true
            }
            guard let partials = messagePartials[roomId] else { continue }
            for partial in partials.values {
                if let idx = rooms[roomIdx].messages.firstIndex(where: { $0.id == partial.id }) {
                    rooms[roomIdx].messages[idx] = partial
                } else {
                    rooms[roomIdx].messages.append(partial)
                }
                changed = true
            }
        }
        if changed { snapshot.rooms = rooms }
    }

     func discardPendingRoomPartials(roomId: String) {
        pendingRoomMessagePartials.removeValue(forKey: roomId)
        pendingRoomLiveReplies.removeValue(forKey: roomId)
    }

     func upsertRoomMessage(roomId: String, message: SyncedRoomMessage) {
        pendingRoomMessagePartials[roomId]?.removeValue(forKey: message.id)
        guard var currentRooms = snapshot.rooms,
              let roomIdx = currentRooms.firstIndex(where: { $0.id == roomId }) else { return }
        var room = currentRooms[roomIdx]
        if let idx = room.messages.firstIndex(where: { $0.id == message.id }) {
            room.messages[idx] = message
        } else {
            room.messages.append(message)
        }
        currentRooms[roomIdx] = room
        snapshot.rooms = currentRooms
    }

}
