import Foundation
import Observation
import UIKit
import UserNotifications

/// Shown to the user when a room cannot be created.
public struct RoomCreationError: LocalizedError, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

@Observable
@MainActor
public final class BotLoftStore {
    public var snapshot: WorkspaceSnapshot = .empty
    public var typingByBotId: [String: Bool] = [:]

    // MARK: - Direct Hark State (Mobile Direct Mode)
    public var harkDirectCredentials: HarkDirectCredentials?
    public var preferDirectHark: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectHark, forKey: HarkDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var harkDirectAuthExpired = false
    public var harkDirectStatusError: String?
    public var harkDirectHistoryLoadingBotId: String?
    /// Bot whose Hark project switch / create is in flight (drives the header spinner).
    public var harkProjectBusyBotId: String?
    public var harkProjectError: String?

    // MARK: - Direct Gemini Web State (Mobile Direct Mode)
    public var geminiWebDirectCredentials: GeminiWebDirectCredentials?
    public var preferDirectGeminiWeb: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectGeminiWeb, forKey: GeminiWebDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var geminiWebDirectAuthExpired = false
    public var geminiWebDirectStatusError: String?
    public var geminiWebDirectHistoryLoadingBotId: String?
    public var geminiWebModels: [GeminiWebModelOption] = []
    public var geminiWebModelsLoading = false
    public var selectedGeminiWebModelId: String {
        didSet {
            UserDefaults.standard.set(selectedGeminiWebModelId, forKey: GeminiWebDirectAuth.selectedModelIdDefaultsKey)
        }
    }
    public var geminiWebConversations: [GeminiWebConversationSummary] = []
    public var geminiWebConversationsLoading = false

    // MARK: - Direct ChatGPT Dot State (Mobile Direct Mode)
    public var dotDirectCredentials: DotDirectCredentials?
    public var preferDirectDot: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectDot, forKey: DotDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var dotDirectAuthExpired = false
    public var dotDirectStatusError: String?
    public var dotDirectHistoryLoadingBotId: String?
    public var dotProfiles: [DotDirectProfile] = []
    public var dotProfilesLoading = false
    public var dotModels: [DotDirectModelOption] = []
    public var dotModelsLoading = false
    public var dotQuota: DotQuotaSnapshot?
    public var dotQuotaLoading = false
    public var dotQuotaError: String?
    /// Empty string = Dot Room mode (Calpico); non-empty = Codex App-Server native model id (e.g. `gpt-6-astra`).
    public var selectedDotModelId: String {
        didSet {
            UserDefaults.standard.set(selectedDotModelId, forKey: DotDirectAuth.selectedModelIdDefaultsKey)
        }
    }
    /// Active native threadId per bot when using Codex App-Server model mode.
    public var dotNativeThreadByBotId: [String: String] = [:]
     struct DotPendingNativeTurn: Codable {
        let checkpoint: DotNativeTurnCheckpoint
        let userMessageId: String
        let replyMessageId: String
    }

     struct DotNativeBindings: Codable {
        let loginScope: String
        let threads: [String: String]
        let pending: [String: DotPendingNativeTurn]
    }

     static let dotNativeBindingsKey = "botloft.dot.nativeBindings.v1"
     var dotNativePendingByBotId: [String: DotPendingNativeTurn] = [:]

     func restoreDotNativeBindings() {
        guard let loginScope = dotDirectCredentials?.refreshSessionKey,
              let data = UserDefaults.standard.data(forKey: Self.dotNativeBindingsKey),
              let saved = try? JSONDecoder().decode(DotNativeBindings.self, from: data),
              saved.loginScope == loginScope else { return }
        dotNativeThreadByBotId = saved.threads
        dotNativePendingByBotId = saved.pending
    }

     func persistDotNativeBindings() {
        guard let loginScope = dotDirectCredentials?.refreshSessionKey else {
            UserDefaults.standard.removeObject(forKey: Self.dotNativeBindingsKey)
            return
        }
        let saved = DotNativeBindings(loginScope: loginScope, threads: dotNativeThreadByBotId, pending: dotNativePendingByBotId)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.dotNativeBindingsKey)
        }
    }


    // MARK: - Direct Cue State
    public var cueDirectCredentials: CueDirectCredentials?
    public var cueDirectStatusError: String?
    public var cueDirectAuthExpired = false
    public var cueAgents: [CueAgent] = []
    public var cueCredits: String?
    public var cueCreditsLoading = false
    var cueCreditsRefreshGeneration: UInt64 = 0
     var cueDirectTasks: [String: Task<Void, Never>] = [:]
     var cueDirectGeneration: [String: UInt64] = [:]
     var cueReconcileTasks: [String: Task<Void, Never>] = [:]
     struct CuePending: Codable {
        let checkpoint: CueTurnCheckpoint
        let userMessageId: String
        let replyMessageId: String
    }
     var cuePendingByBotId: [String: CuePending] = [:]
     static let cuePendingKey = "botloft.cue.pending.v1"
     static let cueLocalClearKey = "botloft.cue.localClear.v1"
     var cueLocalClearBySession: [String: Double] = [:]

     func persistCuePending() {
        if let data = try? JSONEncoder().encode(cuePendingByBotId) {
            UserDefaults.standard.set(data, forKey: Self.cuePendingKey)
        }
    }

    // MARK: - Antigravity relay state
    public var antigravityRelayCredentials: AntigravityRelayCredentials?
    public var antigravityRelayStatusError: String?
    public var antigravityRelayAuthExpired = false
    public var antigravityRelayAgent: String = UserDefaults.standard.string(forKey: "botloft.agrelay.agent.v1") ?? "" {
        didSet { UserDefaults.standard.set(antigravityRelayAgent, forKey: "botloft.agrelay.agent.v1") }
    }
    public var antigravityModels: [AntigravityRelayModel] = []
    public var antigravityUsage: [AntigravityRelayUsage] = []
    public var antigravityModelsLoading = false
    public var antigravityUsageLoading = false
    public var antigravityModelSelections: [String: String] =
        UserDefaults.standard.dictionary(forKey: "botloft.agrelay.models.v1") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(antigravityModelSelections, forKey: "botloft.agrelay.models.v1") }
    }
    struct AntigravityPending: Codable {
        let turnId: String
        let conversationId: String
        let userMessageId: String
        let replyMessageId: String
    }
    static let antigravityPendingKey = "botloft.agrelay.pending.v1"
    var antigravityPendingByBotId: [String: AntigravityPending] = [:]
    var antigravityRelayTasks: [String: Task<Void, Never>] = [:]
    var antigravityRelayGeneration: [String: UInt64] = [:]
    var antigravityReconcileTasks: [String: Task<Void, Never>] = [:]

    // MARK: - Direct Meta Muse State (Mobile Direct Mode)
    public var museDirectCredentials: MuseDirectCredentials?
    public var preferDirectMuse: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectMuse, forKey: MuseDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var museDirectAuthExpired = false
    public var museDirectStatusError: String?
    public var museDirectHistoryLoadingBotId: String?
    public var museSessions: [MuseDirectSession] = []
    public var museSessionsLoading = false

    // MARK: - Rooms: Web Session Members (experimental, off by default)
    public static let webRoomMembersDefaultsKey = "botloft.rooms.webMembersExperimental"
    /// When off, on-device rooms use native direct members only; web sessions stay single-chat.
    public var webRoomMembersEnabled: Bool {
        didSet {
            UserDefaults.standard.set(webRoomMembersEnabled, forKey: Self.webRoomMembersDefaultsKey)
        }
    }

    // MARK: - Locally Hidden Bots (Desktop-synced & Native Direct only)
    public static let hiddenBotIdsDefaultsKey = "botloft.hiddenBotIds"
    public private(set) var hiddenBotIds: Set<String> = []

    // MARK: - Local Bot Renames (display-only, this device)
    public private(set) var customBotNames: [String: String] = BotNameOverrides.load()

     let diskStore = WorkspaceDiskStore(
        directory: BotLoftStore.workspaceDirectory,
        legacyFile: BotLoftStore.cacheUrl
    )
     var cacheSaveRevision: UInt64 = 0
    /// False until the cache has been read from disk; the app shows a placeholder until then.
    public internal(set) var isWorkspaceLoaded = false
     var cacheSaveTask: Task<Void, Never>?
     var pendingDeltas: [String: SyncedMessage] = [:]
     var deltaFlushTask: Task<Void, Never>?
     var harkDirectWatchTasks: [String: Task<Void, Never>] = [:]
     var harkDirectWatchTokens: [String: UUID] = [:]
     var harkDirectGeneration: [String: UInt64] = [:]
     var pendingDirectHarkProjects: [String: [HarkPendingProject]] = [:]
     var geminiWebDirectTasks: [String: Task<Void, Never>] = [:]
     var geminiWebDirectGeneration: [String: UInt64] = [:]
     var geminiWebKeepaliveTask: Task<Void, Never>?
    var geminiWebKeepaliveHandlerReady = false
     var didRequestNotificationPermission = false
    /// Replaced in tests so they never touch the system notification settings.
    @ObservationIgnored var notificationPermission = NotificationPermissionRequester.live
     var dotDirectTasks: [String: Task<Void, Never>] = [:]
     var dotDirectGeneration: [String: UInt64] = [:]
     var dotDirectActiveDotIdByBotId: [String: String] = [:]
     var museDirectTasks: [String: Task<Void, Never>] = [:]
     var museDirectGeneration: [String: UInt64] = [:]
     var localRoomTasks: [String: Task<Void, Never>] = [:]
     var localRoomGeneration: [String: UInt64] = [:]
     var localRoomSessionMap: [String: [String: String]] = [:]
     var pendingRoomMessagePartials: [String: [String: SyncedRoomMessage]] = [:]
     var pendingRoomLiveReplies: [String: SyncedRoomMessage] = [:]
     var roomPartialFlushTask: Task<Void, Never>?
     var localRoomMemberTasks: [String: Task<LocalRoomMemberReply, Error>] = [:]
     var localRoomMemberReplyIds: [String: String] = [:]
     var stoppedRoomMemberKeys: Set<String> = []

     nonisolated static var cacheUrl: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BotArk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("workspace-cache.json")
    }

     nonisolated static var workspaceDirectory: URL {
        cacheUrl.deletingLastPathComponent().appendingPathComponent("workspace-v2", isDirectory: true)
    }

    /// Data URL of chat media the cache keeps in its own file, or nil when the file is gone.
    /// Reads the disk, so call it off the main thread for anything large.
    public nonisolated static func storedMediaDataURL(reference: String, botId: String) -> String? {
        WorkspaceDiskStore.storedMedia(reference: reference, conversationId: botId, in: workspaceDirectory)
    }

    public init() {
        // Desktop pairing is retired: the app works on its own and never reconnects to a computer.
        KeychainStore.clearPairedDesktop()
        self.harkDirectCredentials = KeychainStore.loadHarkDirectCredentials()
        self.preferDirectHark = UserDefaults.standard.bool(forKey: HarkDirectAuth.preferDirectDefaultsKey)
        self.geminiWebDirectCredentials = KeychainStore.loadGeminiWebDirectCredentials()
        self.preferDirectGeminiWeb = UserDefaults.standard.bool(forKey: GeminiWebDirectAuth.preferDirectDefaultsKey)
        self.selectedGeminiWebModelId = UserDefaults.standard.string(forKey: GeminiWebDirectAuth.selectedModelIdDefaultsKey) ?? ""
        self.cueDirectCredentials = KeychainStore.loadCueDirectCredentials()
        self.antigravityRelayCredentials = KeychainStore.loadAntigravityRelayCredentials()
        self.antigravityPendingByBotId = (UserDefaults.standard.data(forKey: Self.antigravityPendingKey)
            .flatMap { try? JSONDecoder().decode([String: AntigravityPending].self, from: $0) }) ?? [:]
        self.cuePendingByBotId = (UserDefaults.standard.data(forKey: Self.cuePendingKey)
            .flatMap { try? JSONDecoder().decode([String: CuePending].self, from: $0) }) ?? [:]
        self.cueLocalClearBySession = UserDefaults.standard.dictionary(forKey: Self.cueLocalClearKey) as? [String: Double] ?? [:]
        self.dotDirectCredentials = KeychainStore.loadDotDirectCredentials()
        self.preferDirectDot = UserDefaults.standard.bool(forKey: DotDirectAuth.preferDirectDefaultsKey)
        self.selectedDotModelId = UserDefaults.standard.string(forKey: DotDirectAuth.selectedModelIdDefaultsKey) ?? ""
        self.museDirectCredentials = KeychainStore.loadMuseDirectCredentials()
        self.preferDirectMuse = UserDefaults.standard.bool(forKey: MuseDirectAuth.preferDirectDefaultsKey)
        self.webRoomMembersEnabled = UserDefaults.standard.bool(forKey: Self.webRoomMembersDefaultsKey)
        let savedHidden = UserDefaults.standard.stringArray(forKey: Self.hiddenBotIdsDefaultsKey) ?? []
        self.hiddenBotIds = Set(savedHidden)
        if let rawData = UserDefaults.standard.data(forKey: LocalRoomOrchestrator.sessionMapDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: rawData) {
            self.localRoomSessionMap = decoded
        }
        restoreDotNativeBindings()
        let store = diskStore
        Task { @MainActor [weak self] in
            let loaded = await store.load()
            self?.finishLoadingWorkspace(loaded)
        }
        Task { [weak self] in
            await DotDirectClient.shared.setRefreshedCredentialsHandler { [weak self] original, refreshed in
                await MainActor.run {
                    guard let self, let current = self.dotDirectCredentials,
                          current.acceptsRefresh(original: original, result: refreshed) else { return }
                    self.dotDirectCredentials = refreshed
                    self.dotDirectAuthExpired = false
                    KeychainStore.saveDotDirectCredentials(refreshed)
                    self.persistDotNativeBindings()
                }
            }
        }
        Task { [weak self] in
            await GeminiWebDirectClient.shared.setRotatedCookiesHandler { [weak self] sessionKey, rotated in
                await MainActor.run {
                    self?.storeRotatedGeminiWebCookies(rotated, sessionKey: sessionKey)
                }
            }
            await MainActor.run {
                self?.geminiWebKeepaliveHandlerReady = true
                if self?.isWorkspaceLoaded == true { self?.startGeminiWebKeepalive() }
            }
        }
    }

    // MARK: - Derived Helpers

    /// Bots visible in the sidebar list and agent switcher (excludes locally hidden non-standalone bots).
    public var visibleBots: [SyncedBot] {
        snapshot.bots.filter { $0.isStandaloneWeb || !hiddenBotIds.contains($0.id) }
    }

    /// Non-standalone bots currently hidden on this device (restorable in Settings).
    public var hiddenBots: [SyncedBot] {
        snapshot.bots.filter { !$0.isStandaloneWeb && hiddenBotIds.contains($0.id) }
    }

    /// Locally hides a desktop-synced or native Hark direct bot on this device only.
    /// Does not modify desktop or server state. Standalone web bots use deletion instead.
    public func hideBot(botId: String) {
        if let bot = snapshot.bots.first(where: { $0.id == botId }), bot.isStandaloneWeb {
            return
        }
        guard hiddenBotIds.insert(botId).inserted else { return }
        persistHiddenBotIds()
    }

    /// Restores a previously hidden bot back into the sidebar list.
    public func unhideBot(botId: String) {
        guard hiddenBotIds.remove(botId) != nil else { return }
        persistHiddenBotIds()
    }

    /// Restores all locally hidden bots back into the sidebar list.
    public func unhideAllBots() {
        guard !hiddenBotIds.isEmpty else { return }
        hiddenBotIds.removeAll()
        persistHiddenBotIds()
    }

    /// Name shown in the UI for a bot: the user's local rename, or the bot's own name.
    public func displayName(for bot: SyncedBot) -> String {
        customBotNames[bot.id] ?? bot.name
    }

    /// Locally renames a bot on this device. An empty name restores the default.
    /// Display-only: credentials, sessions and desktop state are untouched.
    public func renameBot(botId: String, to rawName: String) {
        if let name = BotNameOverrides.normalized(rawName) {
            customBotNames[botId] = name
        } else {
            customBotNames.removeValue(forKey: botId)
        }
        BotNameOverrides.save(customBotNames)
    }

     func persistHiddenBotIds() {
        if hiddenBotIds.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.hiddenBotIdsDefaultsKey)
        } else {
            UserDefaults.standard.set(Array(hiddenBotIds).sorted(), forKey: Self.hiddenBotIdsDefaultsKey)
        }
    }

    public var isHarkDirectSignedIn: Bool {
        harkDirectCredentials?.hasSessionCookie == true && !harkDirectAuthExpired
    }

    public func isHarkDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .hark, !bot.isStandaloneWeb else { return false }
        return true
    }

    public var isGeminiWebDirectSignedIn: Bool {
        geminiWebDirectCredentials?.hasSigningCookie == true && !geminiWebDirectAuthExpired
    }

    public func isGeminiWebDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .geminiWeb, !bot.isStandaloneWeb else { return false }
        return true
    }

    public var selectedGeminiWebModel: GeminiWebModelOption? {
        guard !selectedGeminiWebModelId.isEmpty else { return nil }
        return geminiWebModels.first { $0.id == selectedGeminiWebModelId }
    }

    public var isDotDirectSignedIn: Bool {
        guard let creds = dotDirectCredentials else { return false }
        return !dotDirectAuthExpired && creds.isUsableOrRefreshable()
    }

    public func isDotDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .dot, !bot.isStandaloneWeb else { return false }
        return true
    }

    public var selectedDotModel: DotDirectModelOption? {
        guard !selectedDotModelId.isEmpty else { return nil }
        return dotModels.first { $0.id == selectedDotModelId }
    }

    public var isMuseDirectSignedIn: Bool {
        guard let creds = museDirectCredentials, creds.hasHatchSession else { return false }
        return !museDirectAuthExpired
    }

    public func isMuseDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .metaMuse, !bot.isStandaloneWeb else { return false }
        return true
    }

    public func isNativeDirectSignedIn(for platform: PlatformId) -> Bool {
        switch platform {
        case .hark: return isHarkDirectSignedIn
        case .geminiWeb: return isGeminiWebDirectSignedIn
        case .dot: return isDotDirectSignedIn
        case .cue: return isCueDirectSignedIn
        case .antigravity: return isAntigravityRelaySignedIn
        case .metaMuse: return isMuseDirectSignedIn
        default: return false
        }
    }

    public func isNativeDirectReady(for bot: SyncedBot) -> Bool {
        !bot.isStandaloneWeb && isNativeDirectSignedIn(for: bot.platformId)
    }

    public var signedInDirectCount: Int {
        var count = 0
        if isGeminiWebDirectSignedIn { count += 1 }
        if isDotDirectSignedIn { count += 1 }
        if isCueDirectSignedIn { count += 1 }
        if isAntigravityRelaySignedIn { count += 1 }
        if isMuseDirectSignedIn { count += 1 }
        if isHarkDirectSignedIn { count += 1 }
        return count
    }

    /// Returns `true` when the chat list shows an agent for `platform`, web session or direct.
    public func hasVisibleBot(for platform: PlatformId) -> Bool {
        visibleBots.contains { $0.platformId == platform }
    }

    /// Returns `true` when at least one standalone Web Shell bot exists for `platform`.
    public func hasStandaloneWebBot(for platform: PlatformId) -> Bool {
        snapshot.bots.contains { $0.platformId == platform && $0.isStandaloneWeb && !hiddenBotIds.contains($0.id) }
    }

    /// Returns an existing standalone Web Shell bot for `platform`, or creates one immediately
    /// so tapping any platform opens its native web shell in a single tap.
    @discardableResult
    public func ensureStandaloneWebBot(for platform: PlatformId) -> SyncedBot {
        if let existing = snapshot.bots.first(where: { $0.platformId == platform && $0.isStandaloneWeb }) {
            if hiddenBotIds.contains(existing.id) {
                unhideBot(botId: existing.id)
            }
            return existing
        }
        return addStandaloneWebBot(platformId: platform, name: platform.displayName)
    }

    /// Returns the existing native direct bot for `platform`, creating it if the user is already
    /// signed in on this device. Returns `nil` when the user has not signed in yet.
    public func ensureLocalNativeBot(for platform: PlatformId) -> SyncedBot? {
        guard isNativeDirectSignedIn(for: platform) else { return nil }
        switch platform {
        case .geminiWeb:
            if let creds = geminiWebDirectCredentials { ensureNativeGeminiWebBotIfNeeded(credentials: creds) }
        case .dot:
            if let creds = dotDirectCredentials { ensureNativeDotBotIfNeeded(credentials: creds) }
        case .cue:
            ensureNativeCueBots()
        case .antigravity:
            ensureNativeAntigravityBot()
        case .metaMuse:
            if let creds = museDirectCredentials { ensureNativeMuseBotIfNeeded(credentials: creds) }
        case .hark:
            if let creds = harkDirectCredentials { ensureNativeHarkBotIfNeeded(credentials: creds) }
        default:
            return nil
        }
        return snapshot.bots.first { $0.platformId == platform && !$0.isStandaloneWeb }
    }

    public func status(for bot: SyncedBot) -> ConnectionStatus {
        if bot.isStandaloneWeb { return .online }
        if isHarkDirectActive(for: bot) {
            return isHarkDirectSignedIn ? .online : .offline
        }
        if isGeminiWebDirectActive(for: bot) {
            return isGeminiWebDirectSignedIn ? .online : .offline
        }
        if isDotDirectActive(for: bot) {
            return isDotDirectSignedIn ? .online : .offline
        }
        if isCueDirectActive(for: bot) { return isCueDirectSignedIn ? .online : .offline }
        if isAntigravityRelayActive(for: bot) { return isAntigravityRelaySignedIn ? .online : .offline }
        if isMuseDirectActive(for: bot) {
            return isMuseDirectSignedIn ? .online : .offline
        }
        return .offline
    }

    public var hasStandaloneBots: Bool {
        snapshot.bots.contains(where: \.isStandaloneWeb) || isHarkDirectSignedIn || isGeminiWebDirectSignedIn || isDotDirectSignedIn || isCueDirectSignedIn || isAntigravityRelaySignedIn || isMuseDirectSignedIn
    }

    public func canSend(to bot: SyncedBot) -> Bool {
        if bot.isStandaloneWeb { return true }
        if isHarkDirectActive(for: bot) { return isHarkDirectSignedIn }
        if isGeminiWebDirectActive(for: bot) { return isGeminiWebDirectSignedIn }
        if isDotDirectActive(for: bot) { return isDotDirectSignedIn }
        if isCueDirectActive(for: bot) { return isCueDirectSignedIn }
        if isAntigravityRelayActive(for: bot) { return isAntigravityRelaySignedIn }
        if isMuseDirectActive(for: bot) { return isMuseDirectSignedIn }
        return false
    }

    public func transportSummary(for bot: SyncedBot) -> String {
        if bot.isStandaloneWeb {
            return String(localized: "Direct Connection from This Device")
        }
        if isHarkDirectActive(for: bot) {
            if isHarkDirectSignedIn {
                return String(localized: "Hark.Direct.TransportSummary", defaultValue: "Direct from this iPhone · Hark")
            }
            if harkDirectAuthExpired {
                return String(localized: "Hark.Direct.SessionExpired", defaultValue: "Your Hark sign-in expired. Please sign in again.")
            }
            return String(localized: "Hark.Direct.NotSignedIn", defaultValue: "Sign in to Hark to chat directly from this iPhone.")
        }
        if isGeminiWebDirectActive(for: bot) {
            if isGeminiWebDirectSignedIn {
                return String(localized: "GeminiWeb.Direct.TransportSummary", defaultValue: "Direct from this iPhone · Gemini Web")
            }
            if geminiWebDirectAuthExpired {
                return String(localized: "GeminiWeb.Direct.SessionExpired", defaultValue: "Your Gemini Web sign-in expired. Please sign in again.")
            }
            return String(localized: "GeminiWeb.Direct.NotSignedIn", defaultValue: "Sign in to Gemini Web to chat directly from this iPhone.")
        }
        if isDotDirectActive(for: bot) {
            if isDotDirectSignedIn {
                return String(localized: "Dot.Direct.TransportSummary", defaultValue: "Direct from this iPhone · ChatGPT Dot")
            }
            if dotDirectAuthExpired {
                return String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
            }
            return String(localized: "Dot.Direct.NotSignedIn", defaultValue: "Sign in to ChatGPT Dot to chat directly from this iPhone.")
        }
        if isCueDirectActive(for: bot) {
            return isCueDirectSignedIn ? "Direct from this iPhone · Cue" : "Sign in to Cue to chat directly."
        }
        if isAntigravityRelayActive(for: bot) {
            return isAntigravityRelaySignedIn ? "Direct from this iPhone · Antigravity relay" : "Configure your HTTPS Antigravity relay to chat."
        }
        if isMuseDirectActive(for: bot) {
            if isMuseDirectSignedIn {
                return String(localized: "Muse.Direct.TransportSummary", defaultValue: "Direct from this iPhone · Meta Muse")
            }
            if museDirectAuthExpired {
                return String(localized: "Muse.Direct.SessionExpired", defaultValue: "Your Meta Muse sign-in expired. Please sign in again.")
            }
            return String(localized: "Muse.Direct.NotSignedIn", defaultValue: "Sign in to Meta Muse to chat directly from this iPhone.")
        }
        return String(localized: "Offline")
    }

    /// Where the retired Roundtable feature kept its records. An update leaves the file alone;
    /// only "Clear All Data" removes it.
    nonisolated static var legacyRoundtableFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("roundtables.json")
    }

    /// Name prefix of the videos written to the temporary folder so they can be played.
    public nonisolated static let temporaryVideoPrefix = "botloft_vid_"

    /// Removes media the app wrote to a temporary folder: videos prepared for playback, in
    /// the given folder, and the Hark reply file downloaded last.
    nonisolated static func removeTemporaryMediaFiles(in folder: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(temporaryVideoPrefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        HarkDirectClient.removeDownloadedReplyFiles()
    }

    public func wipeAllLocalData() {
        let standaloneWebBotIds = snapshot.bots.filter(\.isStandaloneWeb).map(\.id)
        signOutHarkDirect()
        signOutGeminiWebDirect()
        signOutDotDirect()
        signOutCueDirect()
        signOutAntigravityRelay()
        signOutMuseDirect()
        for (_, task) in localRoomTasks { task.cancel() }
        localRoomTasks.removeAll()
        localRoomGeneration.removeAll()
        localRoomSessionMap.removeAll()
        UserDefaults.standard.removeObject(forKey: LocalRoomOrchestrator.sessionMapDefaultsKey)
        KeychainStore.clearLegacyDirectHermesCredentials()
        cacheSaveTask?.cancel()
        cacheSaveTask = nil
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        pendingDeltas.removeAll()
        RenderCache.shared.clearAll()
        snapshot = .empty
        typingByBotId = [:]
        hiddenBotIds.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.hiddenBotIdsDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.antigravityPendingKey)
        customBotNames = [:]
        BotNameOverrides.save([:])
        dotNativeThreadByBotId = [:]
        Self.removeTemporaryMediaFiles()
        // The Roundtable feature is gone, but the records it left behind are still user data.
        if let legacyRoundtables = Self.legacyRoundtableFileURL {
            try? FileManager.default.removeItem(at: legacyRoundtables)
        }
        cacheSaveRevision &+= 1
        let wipeRevision = cacheSaveRevision
        let store = diskStore
        Task.detached(priority: .utility) {
            await store.removeAll(revision: wipeRevision)
        }
        Task {
            await WebBotSessionPool.shared.purgeAllWebData(botIds: standaloneWebBotIds)
        }
    }

    #if DEBUG
    /// Populates a realistic offline workspace snapshot for iOS Simulator UI verification / screenshots.
    public func loadSimulatorDemoFixture(activeHarkProjectId: String? = nil) {
        // The fixture replaces whatever is on disk, so the pending disk load must not overwrite it.
        isWorkspaceLoaded = true
        let now = Date().timeIntervalSince1970 * 1000
        let grp = SyncedGroup(id: "grp_demo", name: "Workspace")
        var harkBot = SyncedBot(
            id: "demo_hark_1",
            platformId: .hark,
            name: "Hark",
            groupId: grp.id,
            pinned: true,
            activeAccountId: "acc_demo_hark",
            activeSessionId: activeHarkProjectId ?? "proj_main",
            lastActivityAt: now - 60_000
        )
        harkBot.harkProjects = [
            SyncedHarkProject(id: "proj_main", title: "Main Chat", main: true, archived: false),
            SyncedHarkProject(id: "proj_launch", title: "BotLoft 发布计划", main: false, archived: false),
            SyncedHarkProject(id: "proj_research", title: "iOS 液态玻璃调研", main: false, archived: false),
            SyncedHarkProject(id: "proj_old", title: "2026 Q3 复盘", main: false, archived: true)
        ]

        let webBot = SyncedBot(
            id: "demo_web_1",
            platformId: .grok,
            name: "Grok Web",
            groupId: grp.id,
            activeAccountId: "acc_demo_web",
            standaloneUrl: "https://grok.com",
            lastActivityAt: now - 300_000
        )

        let desktopBot = SyncedBot(
            id: "demo_desktop_1",
            platformId: .metaMuse,
            name: "Muse",
            groupId: grp.id,
            activeAccountId: "acc_demo_muse",
            lastActivityAt: now - 900_000
        )

        let dotBot = SyncedBot(
            id: "demo_dot_1",
            platformId: .dot,
            name: "Dot",
            groupId: grp.id,
            activeAccountId: "acc_demo_dot",
            lastActivityAt: now - 1_800_000
        )

        var snap = WorkspaceSnapshot.empty
        snap.groups = [grp]
        snap.bots = [harkBot, webBot, desktopBot, dotBot]
        snap.accounts = [
            "acc_demo_hark": SyncedAccount(id: "acc_demo_hark", platformId: .hark, displayName: "Hark", handle: "@hark", status: .online),
            "acc_demo_web": SyncedAccount(id: "acc_demo_web", platformId: .grok, displayName: "Grok Web", handle: "grok.com", status: .online),
            "acc_demo_muse": SyncedAccount(id: "acc_demo_muse", platformId: .metaMuse, displayName: "Muse", handle: "@muse", status: .online),
            "acc_demo_dot": SyncedAccount(id: "acc_demo_dot", platformId: .dot, displayName: "Dot", handle: "@dot", status: .online)
        ]
        snap.messages = [
            "demo_hark_1": [
                SyncedMessage(id: "m1", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "user", text: "帮我整理一下今天 iOS 新版的发布清单。", createdAt: now - 180_000, delivery: "sent"),
                SyncedMessage(id: "m2", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "bot", text: "已经整理好三项重点：\n1. 左侧列表支持左滑删除网页会话与本地隐藏助手\n2. 顶部栏升级为「聊天 / 项目」分段胶囊切换器\n3. 设置页支持随时恢复已隐藏的助手", createdAt: now - 120_000, delivery: "sent"),
                SyncedMessage(id: "m3", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "user", text: "切到项目里也能保留上下文对吧？", createdAt: now - 80_000, delivery: "sent"),
                SyncedMessage(id: "m4", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "bot", text: "是的，点击顶部「项目」可以直接在项目列表里切换或新建项目，切回「聊天」即回到主会话。", createdAt: now - 60_000, delivery: "sent")
            ],
            "demo_desktop_1": [
                SyncedMessage(id: "m5", botId: "demo_desktop_1", accountId: "acc_demo_muse", role: "bot", text: "桌面端已同步最新工作区消息。", createdAt: now - 900_000, delivery: "sent")
            ],
            "demo_dot_1": [
                SyncedMessage(id: "m6", botId: "demo_dot_1", accountId: "acc_demo_dot", role: "bot", text: "已为你准备好今日待办摘要。", createdAt: now - 1_800_000, delivery: "sent")
            ]
        ]

        self.snapshot = snap
    }
    #endif

    // MARK: - Standalone Web Bots (No Computer Needed)

    @discardableResult
    public func addStandaloneWebBot(platformId: PlatformId, name: String, customUrl: String? = nil) -> SyncedBot {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? platformId.displayName : trimmedName
        let rawUrl = (customUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? customUrl!.trimmingCharacters(in: .whitespacesAndNewlines)
            : platformId.defaultHomeUrl
        let finalUrl = rawUrl.hasPrefix("http://") || rawUrl.hasPrefix("https://")
            ? rawUrl
            : "https://\(rawUrl)"
        let host = URL(string: finalUrl)?.host ?? finalUrl

        let suffix = UUID().uuidString.prefix(8).lowercased()
        let accountId = "acc_ios_\(platformId.rawValue)_\(suffix)"
        let botId = "bot_ios_\(platformId.rawValue)_\(suffix)"

        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }

        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: platformId,
            displayName: displayName,
            handle: host,
            status: .online
        )
        let bot = SyncedBot(
            id: botId,
            platformId: platformId,
            name: displayName,
            groupId: groupId,
            activeAccountId: accountId,
            standaloneUrl: finalUrl
        )
        snapshot.bots.insert(bot, at: 0)
        snapshot.messages[botId] = []
        saveCacheToDisk()
        return bot
    }

    public func removeStandaloneBot(botId: String) {
        guard let removed = snapshot.bots.first(where: { $0.id == botId }) else { return }
        snapshot.bots.removeAll { $0.id == botId }
        snapshot.accounts.removeValue(forKey: removed.activeAccountId)
        snapshot.messages.removeValue(forKey: botId)
        saveCacheToDisk()
    }

    /// Converts an existing standalone Web Session bot into a native direct bot on this device.
    /// Returns `(convertedBot, needsLogin)` so the UI can immediately present the platform's
    /// direct login sheet if the user has not signed in natively yet.
    @discardableResult
    public func convertWebBotToNativeDirect(botId: String) -> (bot: SyncedBot, needsLogin: Bool)? {
        guard let idx = snapshot.bots.firstIndex(where: { $0.id == botId }) else { return nil }
        let existing = snapshot.bots[idx]
        guard existing.isStandaloneWeb, existing.platformId.supportsNativeMobileDirect else { return nil }

        let targetPlatform = existing.platformId
        WebBotSessionPool.shared.remove(botId: botId)

        // If another native bot for the same platform already exists, remove the duplicate web row and focus it.
        if let existingNative = snapshot.bots.first(where: { $0.platformId == targetPlatform && !$0.isStandaloneWeb }) {
            removeStandaloneBot(botId: botId)
            unhideBot(botId: existingNative.id)
            let needsLogin: Bool = switch targetPlatform {
            case .hark: !isHarkDirectSignedIn
            case .geminiWeb: !isGeminiWebDirectSignedIn
            case .dot: !isDotDirectSignedIn
            case .metaMuse: !isMuseDirectSignedIn
            default: false
            }
            return (existingNative, needsLogin)
        }

        snapshot.bots[idx].standaloneUrl = nil
        snapshot.messages[botId] = snapshot.messages[botId] ?? []
        if var acc = snapshot.accounts[existing.activeAccountId] {
            switch targetPlatform {
            case .hark:
                acc.handle = harkDirectCredentials?.handle ?? "app.hark.com"
                acc.status = isHarkDirectSignedIn ? .online : .offline
            case .geminiWeb:
                acc.handle = geminiWebDirectCredentials?.email ?? "gemini.google.com"
                acc.status = isGeminiWebDirectSignedIn ? .online : .offline
            case .dot:
                acc.handle = dotDirectCredentials?.email ?? "chatgpt.com/dots"
                acc.status = isDotDirectSignedIn ? .online : .offline
            case .metaMuse:
                acc.handle = museDirectCredentials?.displayName ?? "muse.ai"
                acc.status = isMuseDirectSignedIn ? .online : .offline
            default:
                break
            }
            snapshot.accounts[existing.activeAccountId] = acc
        }
        let converted = snapshot.bots[idx]
        saveCacheToDisk()
        let needsLogin: Bool = switch targetPlatform {
        case .hark: !isHarkDirectSignedIn
        case .geminiWeb: !isGeminiWebDirectSignedIn
        case .dot: !isDotDirectSignedIn
        case .metaMuse: !isMuseDirectSignedIn
        default: false
        }
        return (converted, needsLogin)
    }

    /// Converts a native/direct bot back into an isolated Web Session bot.
    /// The bot identity and message history are preserved so switching is reversible.
    @discardableResult
    public func convertNativeDirectToWebSession(botId: String) -> SyncedBot? {
        guard let idx = snapshot.bots.firstIndex(where: { $0.id == botId }) else { return nil }
        let existing = snapshot.bots[idx]
        guard !existing.isStandaloneWeb, existing.platformId.supportsNativeMobileDirect else { return nil }

        let webUrl = existing.platformId.defaultHomeUrl
        snapshot.bots[idx].standaloneUrl = webUrl.hasPrefix("http://") || webUrl.hasPrefix("https://")
            ? webUrl
            : "https://\(webUrl)"
        if var acc = snapshot.accounts[existing.activeAccountId] {
            acc.handle = URL(string: snapshot.bots[idx].standaloneUrl ?? "")?.host ?? webUrl
            acc.status = .online
            snapshot.accounts[existing.activeAccountId] = acc
        }
        unhideBot(botId: botId)
        saveCacheToDisk()
        return snapshot.bots[idx]
    }

    // MARK: - Messaging

    public func sendMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment] = []
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        let optimisticMedia: [SyncedMediaPart]? = attachments.isEmpty ? nil : attachments.map { att in
            let kind: String
            if att.mimeType.hasPrefix("image/") {
                kind = "image"
            } else if att.mimeType.hasPrefix("video/") {
                kind = "video"
            } else if att.mimeType.hasPrefix("audio/") {
                kind = "audio"
            } else {
                kind = "file"
            }
            return SyncedMediaPart(kind: kind, path: att.dataUrl, name: att.name, mimeType: att.mimeType)
        }

        let clientMsgId = "ios_msg_\(UUID().uuidString.lowercased())"
        let userMsg = SyncedMessage(
            id: clientMsgId,
            botId: bot.id,
            accountId: bot.activeAccountId,
            role: "user",
            text: trimmed,
            createdAt: Date().timeIntervalSince1970 * 1000,
            delivery: "sending",
            media: optimisticMedia
        )
        if isHarkDirectActive(for: bot) {
            await sendDirectHarkMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isGeminiWebDirectActive(for: bot) {
            await sendDirectGeminiWebMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isCueDirectActive(for: bot) {
            await sendDirectCueMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isAntigravityRelayActive(for: bot) {
            await sendDirectAntigravityMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isDotDirectActive(for: bot) {
            await sendDirectDotMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isMuseDirectActive(for: bot) {
            await sendDirectMuseMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        appendOrUpdateMessage(botId: bot.id, message: userMsg)

        markMessageDelivery(
            botId: bot.id,
            messageId: clientMsgId,
            delivery: "failed",
            error: String(
                localized: "Chat.LegacyDesktopAgent",
                defaultValue: "This agent came from the desktop app, which is no longer supported. Add it again with the + button."
            )
        )
    }

    @discardableResult
     func bumpHarkDirectGeneration(for botId: String) -> UInt64 {
        let next = (harkDirectGeneration[botId] ?? 0) &+ 1
        harkDirectGeneration[botId] = next
        return next
    }

    @discardableResult
     func bumpGeminiWebDirectGeneration(for botId: String) -> UInt64 {
        let next = (geminiWebDirectGeneration[botId] ?? 0) &+ 1
        geminiWebDirectGeneration[botId] = next
        return next
    }

    @discardableResult
     func bumpDotDirectGeneration(for botId: String) -> UInt64 {
        let next = (dotDirectGeneration[botId] ?? 0) &+ 1
        dotDirectGeneration[botId] = next
        return next
    }

    @discardableResult
     func bumpMuseDirectGeneration(for botId: String) -> UInt64 {
        let next = (museDirectGeneration[botId] ?? 0) &+ 1
        museDirectGeneration[botId] = next
        return next
    }

    public func stopGeneration(for bot: SyncedBot) {
        if isCueDirectActive(for: bot) || isDotDirectActive(for: bot) || isGeminiWebDirectActive(for: bot)
            || isAntigravityRelayActive(for: bot) {
            flushPendingChatPartial(botId: bot.id)
        }
        bumpHarkDirectGeneration(for: bot.id)
        harkDirectWatchTokens.removeValue(forKey: bot.id)
        if let watchTask = harkDirectWatchTasks.removeValue(forKey: bot.id) {
            watchTask.cancel()
        }
        bumpGeminiWebDirectGeneration(for: bot.id)
        if let gwTask = geminiWebDirectTasks.removeValue(forKey: bot.id) {
            gwTask.cancel()
        }
        bumpDotDirectGeneration(for: bot.id)
        if let dotTask = dotDirectTasks.removeValue(forKey: bot.id) {
            dotTask.cancel()
            let botIdToInterrupt = bot.id
            Task { await DotDirectClient.shared.interruptActiveTurn(forKey: botIdToInterrupt) }
        }
        cueDirectGeneration[bot.id, default: 0] &+= 1
        cueDirectTasks.removeValue(forKey: bot.id)?.cancel()
        if isAntigravityRelayActive(for: bot) { stopAntigravityGeneration(for: bot) }
        bumpMuseDirectGeneration(for: bot.id)
        if let museTask = museDirectTasks.removeValue(forKey: bot.id) {
            museTask.cancel()
            if let creds = museDirectCredentials,
               let sid = bot.activeSessionId, !sid.isEmpty {
                Task { await MuseDirectClient.shared.cancelChat(credentials: creds, sessionId: sid) }
            }
        }
        pendingDeltas.removeValue(forKey: bot.id)
        typingByBotId[bot.id] = false
    }

    public func startNewSession(for bot: SyncedBot) {
        if isGeminiWebDirectActive(for: bot) {
            startNewGeminiWebConversation(for: bot)
            return
        }
        if isDotDirectActive(for: bot) {
            Task { await startNewDotConversation(for: bot) }
            return
        }
        if isCueDirectActive(for: bot) {
            clearLocalCueHistory(for: bot)
            return
        }
        if isAntigravityRelayActive(for: bot) {
            _ = createNewAntigravityConversation(for: bot)
            return
        }
        if isMuseDirectActive(for: bot) {
            Task { await startNewMuseSession(for: bot) }
            return
        }
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            bumpHarkDirectGeneration(for: bot.id)
            snapshot.bots[idx].activeSessionId = nil
            snapshot.messages[bot.id] = []
            saveCacheToDisk()
        }
    }

    // MARK: - Direct Meta Muse (Mobile Direct Native Chat)

    public static let localDirectMuseBotId = "bot_ios_muse_direct"

    public func completeMuseDirectLogin(_ credentials: MuseDirectCredentials) {
        museDirectCredentials = credentials
        museDirectAuthExpired = false
        museDirectStatusError = nil
        KeychainStore.saveMuseDirectCredentials(credentials)
        ensureNativeMuseBotIfNeeded(credentials: credentials)
        Task {
            await refreshMuseSessions()
        }
    }

    public func signOutMuseDirect() {
        for (_, task) in museDirectTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(museDirectGeneration.keys)
        for botId in allBotIds {
            bumpMuseDirectGeneration(for: botId)
        }
        museDirectTasks.removeAll()
        museDirectCredentials = nil
        museDirectAuthExpired = false
        museDirectStatusError = nil
        museSessions = []
        KeychainStore.clearMuseDirectCredentials()
        Task { await MuseDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .metaMuse && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

    private func ensureNativeMuseBotIfNeeded(credentials: MuseDirectCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .metaMuse && !$0.isStandaloneWeb }) {
            let accId = snapshot.bots[existingIdx].activeAccountId
            if var acc = snapshot.accounts[accId] {
                acc.displayName = credentials.displayName ?? acc.displayName
                acc.handle = "muse.ai"
                acc.status = .online
                snapshot.accounts[accId] = acc
            }
            unhideBot(botId: snapshot.bots[existingIdx].id)
            saveCacheToDisk()
            return
        }
        let accountId = "acc_ios_muse_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        let name = credentials.displayName ?? "Meta Muse"
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .metaMuse,
            displayName: name,
            handle: "muse.ai",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectMuseBotId,
            platformId: .metaMuse,
            name: name,
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshMuseSessions() async {
        guard let credentials = museDirectCredentials, isMuseDirectSignedIn else { return }
        museSessionsLoading = true
        defer { museSessionsLoading = false }
        do {
            let list = try await MuseDirectClient.shared.listSessions(credentials: credentials)
            museSessions = list
            museDirectStatusError = nil
            if let primary = list.first(where: { !$0.archived }) ?? list.first {
                for idx in snapshot.bots.indices where snapshot.bots[idx].platformId == .metaMuse && !snapshot.bots[idx].isStandaloneWeb {
                    if snapshot.bots[idx].activeSessionId == nil || snapshot.bots[idx].activeSessionId?.isEmpty == true {
                        snapshot.bots[idx].activeSessionId = primary.id
                    }
                }
            }
        } catch let err as MuseDirectError where err.isAuthFailure {
            museDirectAuthExpired = true
            museDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            museDirectStatusError = error.localizedDescription
        }
    }

    public func switchMuseSession(for bot: SyncedBot, sessionId: String) {
        guard isMuseDirectActive(for: bot) else { return }
        bumpMuseDirectGeneration(for: bot.id)
        museDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = sessionId
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
        let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
        Task {
            await refreshMuseDirectHistory(for: updatedBot, force: true)
        }
    }

    public func startNewMuseSession(for bot: SyncedBot) async {
        guard isMuseDirectActive(for: bot) else { return }
        bumpMuseDirectGeneration(for: bot.id)
        museDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        guard let credentials = museDirectCredentials, isMuseDirectSignedIn else { return }
        do {
            let newSessionId = try await MuseDirectClient.shared.startSession(credentials: credentials)
            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].activeSessionId = newSessionId.isEmpty ? nil : newSessionId
            }
            snapshot.messages[bot.id] = []
            museDirectStatusError = nil
            scheduleCacheSave()
            await refreshMuseSessions()
        } catch let err as MuseDirectError where err.isAuthFailure {
            museDirectAuthExpired = true
            museDirectStatusError = err.localizedDescription
        } catch {
            museDirectStatusError = error.localizedDescription
        }
    }

    public func refreshMuseDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isMuseDirectActive(for: bot),
              let credentials = museDirectCredentials,
              isMuseDirectSignedIn else { return }
        if !force && museDirectTasks[bot.id] != nil { return }

        let gen = museDirectGeneration[bot.id] ?? 0
        museDirectHistoryLoadingBotId = bot.id
        defer {
            if museDirectHistoryLoadingBotId == bot.id {
                museDirectHistoryLoadingBotId = nil
            }
        }

        do {
            var sessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId ?? ""
            if sessionId.isEmpty {
                let sessions = try await MuseDirectClient.shared.listSessions(credentials: credentials)
                guard (museDirectGeneration[bot.id] ?? 0) == gen else { return }
                museSessions = sessions
                if let primary = sessions.first(where: { !$0.archived }) ?? sessions.first {
                    sessionId = primary.id
                    if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                        snapshot.bots[idx].activeSessionId = sessionId
                    }
                }
            }
            guard !sessionId.isEmpty else { return }

            let mapped = try await MuseDirectClient.shared.fetchHistory(
                credentials: credentials,
                sessionId: sessionId,
                limit: 50,
                botId: bot.id,
                accountId: bot.activeAccountId
            )
            guard (museDirectGeneration[bot.id] ?? 0) == gen else { return }
            if !mapped.isEmpty {
                snapshot.messages[bot.id] = mapped
                if let lastTs = mapped.last?.createdAt,
                   let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                    snapshot.bots[idx].lastActivityAt = max(snapshot.bots[idx].lastActivityAt, lastTs)
                }
                scheduleCacheSave()
            }
            museDirectStatusError = nil
        } catch let err as MuseDirectError where err.isAuthFailure {
            museDirectAuthExpired = true
            museDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            museDirectStatusError = error.localizedDescription
        }
    }

    private func sendDirectMuseMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        guard let credentials = museDirectCredentials, isMuseDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "Muse.Direct.NotSignedIn", defaultValue: "Sign in to Meta Muse to chat directly from this iPhone.")
            )
            return
        }

        let generation = bumpMuseDirectGeneration(for: bot.id)
        museDirectTasks.removeValue(forKey: bot.id)?.cancel()

        let existingBotIds: Set<String> = Set(
            (snapshot.messages[bot.id] ?? [])
                .filter { $0.role == "bot" }
                .map { msg -> String in
                    if msg.id.hasPrefix("muse_native_") {
                        return String(msg.id.dropFirst("muse_native_".count))
                    }
                    return msg.id
                }
        )

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "muse_reply_\(UUID().uuidString.prefix(12))"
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
        museDirectStatusError = nil

        let activeSessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId
        let botId = bot.id
        let accountId = bot.activeAccountId

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let finalUpdate = try await MuseDirectClient.shared.streamChat(
                    credentials: credentials,
                    text: text,
                    sessionId: activeSessionId,
                    attachments: attachments,
                    knownAssistantIds: existingBotIds,
                    onAck: { [weak self] ackedSessionId in
                        await MainActor.run {
                            guard let self, (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                            if !ackedSessionId.isEmpty,
                               let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                                self.snapshot.bots[idx].activeSessionId = ackedSessionId
                            }
                        }
                    },
                    onUpdate: { [weak self] partial in
                        await MainActor.run {
                            guard let self, (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                            let partialMedia = partial.media.map { $0.toSyncedMediaPart() }
                            let msg = SyncedMessage(
                                id: replyId,
                                botId: botId,
                                accountId: accountId,
                                role: "bot",
                                text: partial.text,
                                createdAt: placeholderReply.createdAt,
                                tools: partial.tools.isEmpty ? nil : partial.tools,
                                media: partialMedia.isEmpty ? nil : partialMedia
                            )
                            self.appendOrUpdateMessage(botId: botId, message: msg)
                        }
                    }
                )

                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                let resolvedMedia: [SyncedMediaPart]
                if finalUpdate.media.isEmpty {
                    resolvedMedia = []
                } else {
                    resolvedMedia = await MuseDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: finalUpdate.media
                    )
                }
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }

                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                let finalMsgId = finalUpdate.messageId.isEmpty ? replyId : "muse_native_\(finalUpdate.messageId)"
                if finalMsgId != replyId {
                    self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                }
                let finalMsg = SyncedMessage(
                    id: finalMsgId,
                    botId: botId,
                    accountId: accountId,
                    role: "bot",
                    text: finalUpdate.text,
                    createdAt: Date().timeIntervalSince1970 * 1000,
                    tools: finalUpdate.tools.isEmpty ? nil : finalUpdate.tools,
                    media: resolvedMedia.isEmpty ? nil : resolvedMedia
                )
                self.appendOrUpdateMessage(botId: botId, message: finalMsg)
                if !finalUpdate.sessionId.isEmpty,
                   let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                    self.snapshot.bots[idx].activeSessionId = finalUpdate.sessionId
                    self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                }
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshMuseDirectHistory(for: currentBot, force: true)
                    await self.refreshMuseSessions()
                }
            } catch let err as MuseDirectError where err.isAuthFailure {
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                self.museDirectAuthExpired = true
                self.museDirectStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
            } catch let err as MuseDirectError {
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.museDirectStatusError = err.localizedDescription
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshMuseDirectHistory(for: currentBot, force: true)
                }
            } catch {
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                self.museDirectStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        museDirectTasks[botId] = task
    }


}

/// Persistence for local bot renames (UserDefaults, keyed by bot id).
public enum BotNameOverrides {
    public static let defaultsKey = "botloft.customBotNames"
    public static let maxLength = 40

    public static func load(_ defaults: UserDefaults = .standard) -> [String: String] {
        (defaults.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
    }

    public static func save(_ names: [String: String], _ defaults: UserDefaults = .standard) {
        if names.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else {
            defaults.set(names, forKey: defaultsKey)
        }
    }

    /// Trims whitespace and caps the length; returns nil for an empty name (meaning "use default").
    public static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxLength))
    }

    /// Display name for contexts without store access (UIKit cells, accessibility labels).
    public static func displayName(for bot: SyncedBot) -> String {
        load()[bot.id] ?? bot.name
    }
}

/// Keeps the app alive for a short save after it moves to the background.
/// `end()` is safe to call more than once and from any context.
final class BackgroundTaskGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    @MainActor
    static func begin(name: String) -> BackgroundTaskGuard {
        let guardObject = BackgroundTaskGuard()
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak guardObject] in
            // Time ran out: hand the task back before iOS kills the app.
            MainActor.assumeIsolated { guardObject?.finish() }
        }
        guardObject.lock.lock()
        guardObject.identifier = id
        guardObject.lock.unlock()
        return guardObject
    }

    func end() async {
        await MainActor.run { self.finish() }
    }

    @MainActor
    private func finish() {
        lock.lock()
        let id = identifier
        identifier = .invalid
        lock.unlock()
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }
}
