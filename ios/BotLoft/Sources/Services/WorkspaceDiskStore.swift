import CryptoKit
import CommonCrypto
import Security
import Foundation

/// On-disk layout for the workspace cache. It is written per conversation, so a streaming
/// reply rewrites one small file instead of every chat:
///
///     <directory>/index.json           bots, accounts and rooms, without any messages
///     <directory>/chats/<key>.json     one file per bot conversation
///     <directory>/rooms/<key>.json     one file per room's messages
///     <directory>/media/<key>/<name>   large inline media, stored once per conversation
///
/// Stored media is not read back when the cache is loaded: a loaded message keeps a short
/// reference to its media file, and the chat reads that file when the message is shown
/// (`storedMedia`). Media that arrives during a session stays a `data:` URL until the next launch.
actor WorkspaceDiskStore {
    struct SaveStats: Equatable, Sendable {
        var chatsWritten = 0
        var roomsWritten = 0
        var indexWritten = false
    }

    static let mediaReferencePrefix = "botloft-media:"
    /// Inline media smaller than this stays inside the chat file.
    static let inlineMediaLimit = 4 * 1024

    private struct ChatFile: Codable {
        let botId: String
        let messages: [SyncedMessage]

        init(botId: String, messages: [SyncedMessage]) {
            self.botId = botId
            self.messages = messages
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            botId = try container.decode(String.self, forKey: .botId)
            messages = try container.decode(LossyArray<SyncedMessage>.self, forKey: .messages).elements
        }
    }

    private struct RoomFile: Codable {
        let roomId: String
        let messages: [SyncedRoomMessage]

        init(roomId: String, messages: [SyncedRoomMessage]) {
            self.roomId = roomId
            self.messages = messages
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            roomId = try container.decode(String.self, forKey: .roomId)
            messages = try container.decode(LossyArray<SyncedRoomMessage>.self, forKey: .messages).elements
        }
    }

    private let directory: URL
    private let legacyFile: URL?

    private var savedChats: [String: [SyncedMessage]] = [:]
    private var savedRoomMessages: [String: [SyncedRoomMessage]] = [:]
    private var savedIndex: WorkspaceSnapshot?
    private var mediaNameCache: [String: String] = [:]
    private var lastAppliedRevision: UInt64 = 0
    private var restoring = false

    /// - Parameters:
    ///   - directory: Folder that holds the split layout.
    ///   - legacyFile: The old single-file cache. It is read once when no split layout exists,
    ///     then kept next to it as `workspace-cache.migrated.json`.
    init(directory: URL, legacyFile: URL? = nil) {
        self.directory = directory
        self.legacyFile = legacyFile
    }

    // MARK: - Paths

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var chatsDirectory: URL { directory.appendingPathComponent("chats", isDirectory: true) }
    private var roomsDirectory: URL { directory.appendingPathComponent("rooms", isDirectory: true) }
    private var mediaRootDirectory: URL { directory.appendingPathComponent("media", isDirectory: true) }

    private func mediaDirectory(forKey key: String) -> URL {
        mediaRootDirectory.appendingPathComponent(key, isDirectory: true)
    }

    private var migratedLegacyFile: URL? {
        legacyFile?.deletingLastPathComponent().appendingPathComponent("workspace-cache.migrated.json")
    }

    private var unreadableLegacyFile: URL? {
        legacyFile?.deletingLastPathComponent().appendingPathComponent("workspace-cache.unreadable.json")
    }

    static func isMediaReference(_ path: String) -> Bool {
        path.hasPrefix(mediaReferencePrefix)
    }

    /// Reads one stored media file back as its `data:` URL, or nil when the file is gone.
    /// Reads the disk, so call it off the main thread for anything large.
    static func storedMedia(reference: String, conversationId: String, in directory: URL) -> String? {
        guard isMediaReference(reference) else { return nil }
        let name = String(reference.dropFirst(mediaReferencePrefix.count))
        let fileURL = directory
            .appendingPathComponent("media", isDirectory: true)
            .appendingPathComponent(fileKey(for: conversationId), isDirectory: true)
            .appendingPathComponent(name)
        // A name with a path separator would leave the conversation's own folder.
        guard !name.isEmpty, fileURL.lastPathComponent == name,
              let data = try? Data(contentsOf: fileURL) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// File-system safe name for a bot or room id.
    static func fileKey(for id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Load

    /// Reads the split layout, or the legacy single file when the split layout does not exist yet.
    func load() -> WorkspaceSnapshot? {
        if let data = try? Data(contentsOf: indexURL) {
            if var snapshot = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) {
                savedIndex = snapshot

                var chats: [String: [SyncedMessage]] = [:]
                for url in jsonFiles(in: chatsDirectory) {
                    guard let fileData = try? Data(contentsOf: url),
                          let file = try? JSONDecoder().decode(ChatFile.self, from: fileData) else { continue }
                    chats[file.botId] = file.messages
                }
                snapshot.messages = chats
                savedChats = chats

                var roomMessages: [String: [SyncedRoomMessage]] = [:]
                for url in jsonFiles(in: roomsDirectory) {
                    guard let fileData = try? Data(contentsOf: url),
                          let file = try? JSONDecoder().decode(RoomFile.self, from: fileData) else { continue }
                    roomMessages[file.roomId] = file.messages
                }
                if var rooms = snapshot.rooms {
                    for index in rooms.indices {
                        rooms[index].messages = roomMessages[rooms[index].id] ?? []
                    }
                    snapshot.rooms = rooms
                }
                savedRoomMessages = roomMessages
                return snapshot
            }
            // Keep an index that cannot be read so the next save does not destroy it.
            let backup = directory.appendingPathComponent("index.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: indexURL, to: backup)
        }

        guard let legacyFile, let data = try? Data(contentsOf: legacyFile) else { return nil }
        if let snapshot = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) {
            return snapshot
        }
        if let unreadableLegacyFile {
            try? FileManager.default.removeItem(at: unreadableLegacyFile)
            try? FileManager.default.copyItem(at: legacyFile, to: unreadableLegacyFile)
        }
        return nil
    }

    // MARK: - Save

    /// Writes only what changed since the last load or save. Saves that arrive out of order
    /// (an older `revision` after a newer one) are ignored.
    @discardableResult
    func save(_ snapshot: WorkspaceSnapshot, revision: UInt64? = nil) -> SaveStats {
        var stats = SaveStats()
        guard !restoring else { return stats }
        if let revision {
            guard revision > lastAppliedRevision else { return stats }
            lastAppliedRevision = revision
        }
        for folder in [directory, chatsDirectory, roomsDirectory] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        for (botId, messages) in snapshot.messages {
            if messages.isEmpty || savedChats[botId] == messages { continue }
            let key = Self.fileKey(for: botId)
            let file = ChatFile(botId: botId, messages: externalizeMedia(in: messages, key: key))
            if write(file, to: chatsDirectory.appendingPathComponent(key + ".json")) {
                savedChats[botId] = messages
                stats.chatsWritten += 1
            }
        }
        for botId in Array(savedChats.keys) where (snapshot.messages[botId] ?? []).isEmpty {
            let key = Self.fileKey(for: botId)
            try? FileManager.default.removeItem(at: chatsDirectory.appendingPathComponent(key + ".json"))
            try? FileManager.default.removeItem(at: mediaDirectory(forKey: key))
            savedChats[botId] = nil
        }

        let rooms = snapshot.rooms ?? []
        var roomIdsWithMessages = Set<String>()
        for room in rooms {
            let messages = Self.messagesToPersist(for: room)
            guard !messages.isEmpty else { continue }
            roomIdsWithMessages.insert(room.id)
            if savedRoomMessages[room.id] == messages { continue }
            let key = Self.fileKey(for: room.id)
            let file = RoomFile(roomId: room.id, messages: messages)
            if write(file, to: roomsDirectory.appendingPathComponent(key + ".json")) {
                savedRoomMessages[room.id] = messages
                stats.roomsWritten += 1
            }
        }
        for roomId in Array(savedRoomMessages.keys) where !roomIdsWithMessages.contains(roomId) {
            let key = Self.fileKey(for: roomId)
            try? FileManager.default.removeItem(at: roomsDirectory.appendingPathComponent(key + ".json"))
            savedRoomMessages[roomId] = nil
        }

        var index = snapshot
        index.messages = [:]
        if let snapshotRooms = snapshot.rooms {
            var stripped = snapshotRooms
            for position in stripped.indices {
                stripped[position].messages = []
                stripped[position].liveReply = nil
            }
            index.rooms = stripped
        }
        if savedIndex != index, write(index, to: indexURL) {
            savedIndex = index
            stats.indexWritten = true
            retireLegacyFile()
        }
        return stats
    }

    /// Deletes everything this store wrote, including the legacy file and its backups.
    func removeAll(revision: UInt64? = nil) {
        if let revision {
            // Saves issued before the wipe must not bring files back.
            lastAppliedRevision = max(lastAppliedRevision, revision)
        }
        try? FileManager.default.removeItem(at: directory)
        for url in [legacyFile, migratedLegacyFile, unreadableLegacyFile] {
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
        }
        savedChats = [:]
        savedRoomMessages = [:]
        savedIndex = nil
        mediaNameCache = [:]
    }

    // MARK: - Helpers

    /// A reply still streaming when the app is suspended lives only in `liveReply`, which the
    /// index strips. Keep its text on disk as a failed message so a relaunch shows what arrived
    /// instead of losing it; a finished reply with the same id replaces it on the next save.
    static func messagesToPersist(for room: SyncedRoom) -> [SyncedRoomMessage] {
        guard var live = room.liveReply,
              !live.text.isEmpty,
              !room.messages.contains(where: { $0.id == live.id }) else { return room.messages }
        live.delivery = "failed"
        live.error = String(localized: "Room.Reply.Interrupted", defaultValue: "Reply was interrupted. Part of it may be missing.")
        return room.messages + [live]
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    private func jsonFiles(in folder: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.pathExtension == "json" }
    }

    /// The split layout is complete once the index is written, so the old single file is no
    /// longer read. It is renamed rather than deleted, as a one-time safety copy.
    private func retireLegacyFile() {
        guard let legacyFile, let migratedLegacyFile,
              FileManager.default.fileExists(atPath: legacyFile.path) else { return }
        try? FileManager.default.removeItem(at: migratedLegacyFile)
        try? FileManager.default.moveItem(at: legacyFile, to: migratedLegacyFile)
    }

    private func mediaFileName(for path: String, cacheKey: String) -> String {
        if let cached = mediaNameCache[cacheKey] { return cached }
        let name = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() + ".txt"
        mediaNameCache[cacheKey] = name
        return name
    }

    /// Moves large `data:` URLs out of the chat file into media files and leaves a reference.
    private func externalizeMedia(in messages: [SyncedMessage], key: String) -> [SyncedMessage] {
        let folder = mediaDirectory(forKey: key)
        var referenced = Set<String>()
        var result = messages
        for messageIndex in result.indices {
            guard let media = result[messageIndex].media, !media.isEmpty else { continue }
            var stored: [SyncedMediaPart] = []
            for (offset, part) in media.enumerated() {
                if part.path.hasPrefix(Self.mediaReferencePrefix) {
                    referenced.insert(String(part.path.dropFirst(Self.mediaReferencePrefix.count)))
                    stored.append(part)
                    continue
                }
                let size = part.path.utf8.count
                guard part.path.hasPrefix("data:"), size >= Self.inlineMediaLimit else {
                    stored.append(part)
                    continue
                }
                let cacheKey = "\(key)|\(result[messageIndex].id)|\(offset)|\(size)"
                let name = mediaFileName(for: part.path, cacheKey: cacheKey)
                let fileURL = folder.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    do {
                        try Data(part.path.utf8).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    } catch {
                        // Could not store it separately: keep it inline so nothing is lost.
                        stored.append(part)
                        continue
                    }
                }
                referenced.insert(name)
                stored.append(
                    SyncedMediaPart(
                        kind: part.kind,
                        path: Self.mediaReferencePrefix + name,
                        name: part.name,
                        mimeType: part.mimeType
                    )
                )
            }
            result[messageIndex].media = stored
        }

        let existing = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in existing where !referenced.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        return result
    }
}

// Encrypted local backup format; no plaintext workspace or credential file is written to disk.
struct EncryptedWorkspaceBackup {
    struct Credentials: Codable, Sendable {
        var hark: HarkDirectCredentials?
        var gemini: GeminiWebDirectCredentials?
        var dot: DotDirectCredentials?
        var cue: CueDirectCredentials?
        var muse: MuseDirectCredentials?
        var antigravity: AntigravityRelayCredentials? = nil
    }

    struct Payload: Codable, Sendable {
        let snapshot: WorkspaceSnapshot
        let credentials: Credentials?
    }

    private struct Envelope: Codable {
        let magic: String
        let version: Int
        let iterations: Int
        let salt: Data
        let sealed: Data
    }

    enum BackupError: LocalizedError {
        case invalidPassword, invalidFile, missingMedia, unavailable, writeFailed
        var errorDescription: String? {
            switch self {
            case .invalidPassword: return "Use a password of at least 10 characters."
            case .invalidFile: return "Wrong password or damaged backup file."
            case .missingMedia: return "A chat attachment is missing; backup was not created."
            case .unavailable: return "Finish loading the workspace before backing up or restoring."
            case .writeFailed: return "Restoring the workspace failed; existing data was kept."
            }
        }
    }

    private static let rounds = 210_000
    private static let maximumBytes = 250 * 1024 * 1024

    static func encrypt(_ payload: Payload, password: String) throws -> Data {
        guard password.count >= 10 else { throw BackupError.invalidPassword }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw BackupError.writeFailed }
        let plaintext = try JSONEncoder().encode(payload)
        guard plaintext.count <= maximumBytes else { throw BackupError.invalidFile }
        let key = try deriveKey(password: password, salt: salt, iterations: rounds)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { throw BackupError.writeFailed }
        return try JSONEncoder().encode(Envelope(magic: "botloft-encrypted-backup", version: 1,
                                                  iterations: rounds, salt: salt, sealed: combined))
    }

    static func decrypt(_ data: Data, password: String) throws -> Payload {
        guard data.count <= maximumBytes * 2,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.magic == "botloft-encrypted-backup", envelope.version == 1,
              envelope.iterations == rounds, envelope.salt.count == 16,
              let box = try? AES.GCM.SealedBox(combined: envelope.sealed) else { throw BackupError.invalidFile }
        do {
            let key = try deriveKey(password: password, salt: envelope.salt, iterations: rounds)
            let plaintext = try AES.GCM.open(box, using: key)
            guard plaintext.count <= maximumBytes else { throw BackupError.invalidFile }
            return try JSONDecoder().decode(Payload.self, from: plaintext)
        } catch { throw BackupError.invalidFile }
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let passwordBytes = Array(password.utf8)
        let result = passwordBytes.withUnsafeBytes { pass in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass.baseAddress?.assumingMemoryBound(to: Int8.self),
                                     pass.count, saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                     saltBytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(iterations), &key, key.count)
            }
        }
        guard result == kCCSuccess else { throw BackupError.writeFailed }
        return SymmetricKey(data: Data(key))
    }
}

extension WorkspaceDiskStore {
    func backupPayload(snapshot: WorkspaceSnapshot, credentials: EncryptedWorkspaceBackup.Credentials?) throws -> EncryptedWorkspaceBackup.Payload {
        var copy = snapshot.withoutLocalRelayMessages
        copy.rooms = copy.rooms?.map { room in
            var copy = room
            copy.messages = Self.messagesToPersist(for: room)
            copy.liveReply = nil
            copy.running = false
            return copy
        }
        for (botId, messages) in copy.messages {
            copy.messages[botId] = try messages.map { message in
                var message = message
                message.media = try message.media?.map { part in
                    guard Self.isMediaReference(part.path) else { return part }
                    guard let dataURL = Self.storedMedia(reference: part.path, conversationId: botId, in: directory) else {
                        throw EncryptedWorkspaceBackup.BackupError.missingMedia
                    }
                    return SyncedMediaPart(kind: part.kind, path: dataURL, name: part.name, mimeType: part.mimeType)
                }
                return message
            }
        }
        return EncryptedWorkspaceBackup.Payload(snapshot: copy, credentials: credentials)
    }

    func restore(_ snapshot: WorkspaceSnapshot, revision: UInt64) async throws {
        guard revision > lastAppliedRevision else { throw EncryptedWorkspaceBackup.BackupError.writeFailed }
        restoring = true
        defer { restoring = false }
        let parent = directory.deletingLastPathComponent()
        let staging = parent.appendingPathComponent("workspace-restore-\(UUID().uuidString)", isDirectory: true)
        let rollback = parent.appendingPathComponent("workspace-rollback-\(UUID().uuidString)", isDirectory: true)
        let writer = WorkspaceDiskStore(directory: staging)
        // The staging actor owns its cache, while the live actor serializes all live writes.
        await writer.save(snapshot)
        let result = await writer.load()
        defer { try? FileManager.default.removeItem(at: staging) }
        let expectedChats = snapshot.messages.mapValues(\.count).filter { $0.value > 0 }
        let actualChats = result?.messages.mapValues(\.count) ?? [:]
        let expectedRooms = (snapshot.rooms ?? []).map { $0.id }
        let actualRooms = (result?.rooms ?? []).map { $0.id }
        let expectedRoomCounts = (snapshot.rooms ?? []).map { $0.messages.count }
        let actualRoomCounts = (result?.rooms ?? []).map { $0.messages.count }
        guard let result, result.bots == snapshot.bots,
              actualChats == expectedChats,
              actualRooms == expectedRooms, actualRoomCounts == expectedRoomCounts else {
            throw EncryptedWorkspaceBackup.BackupError.writeFailed
        }
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: directory.path)
        do {
            if existed { try fm.moveItem(at: directory, to: rollback) }
            do { try fm.moveItem(at: staging, to: directory) }
            catch {
                if existed { try? fm.moveItem(at: rollback, to: directory) }
                throw error
            }
            lastAppliedRevision = revision
            savedIndex = nil
            savedChats = [:]
            savedRoomMessages = [:]
            mediaNameCache = [:]
            _ = load()
            if existed { try? fm.removeItem(at: rollback) }
        } catch { throw EncryptedWorkspaceBackup.BackupError.writeFailed }
    }
}
