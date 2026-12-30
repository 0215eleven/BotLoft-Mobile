import Foundation
import Security
import os

private let keychainLog = Logger(subsystem: "BotLoft", category: "Keychain")

/// Hardware-backed iOS Keychain storage for on-device sign-ins.
public enum KeychainStore {
    private static let service = "com.eleven0215.botloft.ios"
    /// Legacy Keychain service retained strictly for read-fallback and cleanup migration.
    private static let legacyService = "com.qybaihe.botark.ios"
    private static let pairedDesktopKey = "paired_desktop_info_v1"
    private static let legacyDirectHermesKey = "direct_hermes_credentials_v1"
    private static let harkDirectCredentialsKey = "direct_hark_credentials_v1"
    private static let geminiWebDirectCredentialsKey = "direct_gemini_web_credentials_v1"
    private static let legacyGeminiOAuthCredentialsKey = "direct_gemini_oauth_credentials_v1"
    private static let dotDirectCredentialsKey = "direct_dot_credentials_v1"
    private static let cueDirectCredentialsKey = "direct_cue_credentials_v1"
    private static let antigravityRelayCredentialsKey = "antigravity_relay_credentials_v1"
    private static let museDirectCredentialsKey = "direct_muse_credentials_v1"

    private static func simulatorFallbackUrl(forKey account: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BotArk/.sim-keychain", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(account).json")
    }

    /// Saves a value, updating the existing item first so a failed write never deletes the old credentials.
    @discardableResult
    public static func save<T: Encodable>(_ value: T, forKey account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else {
            keychainLog.error("Keychain save skipped: encode failed for \(account, privacy: .public)")
            return false
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            do {
                try data.write(to: simulatorFallbackUrl(forKey: account), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return true
            } catch {
                return false
            }
        }
        #endif
        if status != errSecSuccess {
            keychainLog.error("Keychain save failed for \(account, privacy: .public): OSStatus \(status)")
            return false
        }
        return true
    }

    private static func loadData(forKey account: String, service serviceName: String) -> (OSStatus, Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, status == errSecSuccess ? result as? Data : nil)
    }

    public static func load<T: Decodable>(_ type: T.Type, forKey account: String) -> T? {
        let (status, primaryData) = loadData(forKey: account, service: service)
        if let data = primaryData {
            return try? JSONDecoder().decode(type, from: data)
        }
        if status == errSecItemNotFound {
            let (_, legacyData) = loadData(forKey: account, service: legacyService)
            if let data = legacyData {
                return try? JSONDecoder().decode(type, from: data)
            }
        }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement,
           let data = try? Data(contentsOf: simulatorFallbackUrl(forKey: account)) {
            return try? JSONDecoder().decode(type, from: data)
        }
        #endif
        return nil
    }

    public static func delete(forKey account: String) {
        for serviceName in [service, legacyService] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
        #if targetEnvironment(simulator)
        try? FileManager.default.removeItem(at: simulatorFallbackUrl(forKey: account))
        #endif
    }

    /// Removes the pairing record left behind by builds that could pair with the desktop app.
    public static func clearPairedDesktop() {
        delete(forKey: pairedDesktopKey)
    }

    public static func clearLegacyDirectHermesCredentials() {
        delete(forKey: legacyDirectHermesKey)
    }

    @discardableResult
    public static func saveHarkDirectCredentials(_ credentials: HarkDirectCredentials) -> Bool {
        return save(credentials, forKey: harkDirectCredentialsKey)
    }

    public static func loadHarkDirectCredentials() -> HarkDirectCredentials? {
        load(HarkDirectCredentials.self, forKey: harkDirectCredentialsKey)
    }

    public static func clearHarkDirectCredentials() {
        delete(forKey: harkDirectCredentialsKey)
    }

    @discardableResult
    public static func saveGeminiWebDirectCredentials(_ credentials: GeminiWebDirectCredentials) -> Bool {
        return save(credentials, forKey: geminiWebDirectCredentialsKey)
    }

    public static func loadGeminiWebDirectCredentials() -> GeminiWebDirectCredentials? {
        load(GeminiWebDirectCredentials.self, forKey: geminiWebDirectCredentialsKey)
    }

    public static func clearGeminiWebDirectCredentials() {
        delete(forKey: geminiWebDirectCredentialsKey)
    }

    /// Gemini OAuth sign-in was retired; this only removes tokens an older build may have stored.
    public static func clearLegacyGeminiOAuthCredentials() {
        delete(forKey: legacyGeminiOAuthCredentialsKey)
    }

    @discardableResult
    public static func saveCueDirectCredentials(_ credentials: CueDirectCredentials) -> Bool {
        save(credentials, forKey: cueDirectCredentialsKey)
    }

    public static func loadCueDirectCredentials() -> CueDirectCredentials? {
        load(CueDirectCredentials.self, forKey: cueDirectCredentialsKey)
    }

    public static func clearCueDirectCredentials() {
        delete(forKey: cueDirectCredentialsKey)
    }

    @discardableResult
    public static func saveAntigravityRelayCredentials(_ credentials: AntigravityRelayCredentials) -> Bool {
        save(credentials, forKey: antigravityRelayCredentialsKey)
    }

    public static func loadAntigravityRelayCredentials() -> AntigravityRelayCredentials? {
        load(AntigravityRelayCredentials.self, forKey: antigravityRelayCredentialsKey)
    }

    public static func clearAntigravityRelayCredentials() {
        delete(forKey: antigravityRelayCredentialsKey)
    }

    @discardableResult
    public static func saveDotDirectCredentials(_ credentials: DotDirectCredentials) -> Bool {
        return save(credentials, forKey: dotDirectCredentialsKey)
    }

    public static func loadDotDirectCredentials() -> DotDirectCredentials? {
        load(DotDirectCredentials.self, forKey: dotDirectCredentialsKey)
    }

    public static func clearDotDirectCredentials() {
        delete(forKey: dotDirectCredentialsKey)
    }

    @discardableResult
    public static func saveMuseDirectCredentials(_ credentials: MuseDirectCredentials) -> Bool {
        return save(credentials, forKey: museDirectCredentialsKey)
    }

    public static func loadMuseDirectCredentials() -> MuseDirectCredentials? {
        load(MuseDirectCredentials.self, forKey: museDirectCredentialsKey)
    }

    public static func clearMuseDirectCredentials() {
        delete(forKey: museDirectCredentialsKey)
    }
}
