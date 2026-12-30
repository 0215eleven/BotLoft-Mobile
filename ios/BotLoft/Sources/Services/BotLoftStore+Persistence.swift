import Foundation
import UIKit
import UserNotifications

extension BotLoftStore {
     func scheduleDeltaFlush() {
        guard deltaFlushTask == nil else { return }
        deltaFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 33_000_000) // ~30Hz coalesced commits keep UIKit 120Hz scrolling fluid
            guard let self, !Task.isCancelled else { return }
            self.flushPendingDeltas()
        }
    }

     func flushPendingDeltas() {
        deltaFlushTask = nil
        guard !pendingDeltas.isEmpty else { return }
        let batch = pendingDeltas
        pendingDeltas.removeAll(keepingCapacity: true)
        for (botId, message) in batch {
            appendOrUpdateMessage(botId: botId, message: message)
        }
    }

    // MARK: - Local Cache & Notifications

     func appendOrUpdateMessage(botId: String, message: SyncedMessage) {
        var list = snapshot.messages[botId] ?? []
        if let idx = list.firstIndex(where: { $0.id == message.id }) {
            guard list[idx] != message else { return }
            list[idx] = message
        } else {
            list.append(message)
        }
        snapshot.messages[botId] = list
    }

     func markMessageDelivery(botId: String, messageId: String, delivery: String, error: String?) {
        guard var list = snapshot.messages[botId],
              let idx = list.firstIndex(where: { $0.id == messageId }) else { return }
        list[idx].delivery = delivery
        list[idx].error = error
        snapshot.messages[botId] = list
    }

    /// Flushes any pending debounced workspace cache write immediately on a background utility task.
    /// Called when the app goes to the background: folds in pending stream text and writes it out
    /// under a background task so iOS does not suspend the app halfway through the save.
    public func flushCacheToDisk() {
        flushPendingDeltas()
        if roomPartialFlushTask != nil || !pendingRoomMessagePartials.isEmpty || !pendingRoomLiveReplies.isEmpty {
            roomPartialFlushTask?.cancel()
            flushRoomPartials()
        }
        guard isWorkspaceLoaded else { return }
        cacheSaveTask?.cancel()
        cacheSaveTask = nil
        writeWorkspaceToDisk(underBackgroundTask: true)
    }

     func saveCacheToDisk() {
        scheduleCacheSave(immediate: false)
    }

     func scheduleCacheSave(immediate: Bool = false) {
        // Nothing may be written before the cache has been read, or it would be overwritten.
        guard isWorkspaceLoaded else { return }
        cacheSaveTask?.cancel()
        if immediate {
            cacheSaveTask = nil
            writeWorkspaceToDisk()
            return
        }
        cacheSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.cacheSaveTask = nil
            self.writeWorkspaceToDisk()
        }
    }

    /// Hands the current snapshot to the disk store, which writes only the conversations that changed.
     func writeWorkspaceToDisk(underBackgroundTask: Bool = false) {
        cacheSaveRevision &+= 1
        let revision = cacheSaveRevision
        let payload = snapshot.withoutLocalRelayMessages
        let store = diskStore
        let backgroundTask = underBackgroundTask ? BackgroundTaskGuard.begin(name: "BotLoft.saveWorkspace") : nil
        Task.detached(priority: underBackgroundTask ? .userInitiated : .utility) {
            await store.save(payload, revision: revision)
            await backgroundTask?.end()
        }
    }

    /// Called once when the disk store has read the cache off the main thread.
     func finishLoadingWorkspace(_ loaded: WorkspaceSnapshot?) {
        guard !isWorkspaceLoaded else { return }
        if let loaded {
            snapshot = loaded
        }
        isWorkspaceLoaded = true
        if cueDirectCredentials != nil && !cueAgents.isEmpty { ensureNativeCueBots() }
        cleanUpRetiredGeminiOAuth()
    }

    /// Asks for permission to notify when a Hark reply finishes. Called when the app's window
    /// first appears; the system prompt shows only if the user has never answered it.
    public func requestNotificationPermissionAtLaunch() async {
        guard !didRequestNotificationPermission else { return }
        didRequestNotificationPermission = true
        await notificationPermission.requestIfUndetermined()
    }

     func postLocalNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
}
