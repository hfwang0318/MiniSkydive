import Foundation
import MiniSkydiveKit
import Security

/// Local user-private (`chmod 0600`) credential store for Vision LLM and ASR API keys.
///
/// Uses `~/Library/Application Support/Skydive-Agent/credentials.json` instead of the legacy
/// macOS Login Keychain ACL so ad-hoc / open-source builds never trigger repeated
/// "MiniSkydive wants to access your keychain" password dialogs across updates.
enum KeychainStore {
    private static let lock = NSLock()
    private static let legacyService = "ai.miniskydive.app.credentials"
    private static let legacyAccounts = ["vision_llm_api_key", "remote_asr_api_key"]

    private static var storeURL: URL {
        BrainLauncher.supportDirectoryURL.appendingPathComponent("credentials.json")
    }

    static func save(account: String, secret: String) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete(account: account)
            return
        }
        lock.lock()
        defer { lock.unlock() }
        var dict = readMapLocked()
        dict[account] = trimmed
        writeMapLocked(dict)
    }

    static func load(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let val = readMapLocked()[account]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !val.isEmpty else {
            return nil
        }
        return val
    }

    static func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        var dict = readMapLocked()
        guard dict.removeValue(forKey: account) != nil else { return }
        writeMapLocked(dict)
    }

    private static func readMapLocked() -> [String: String] {
        if let data = try? Data(contentsOf: storeURL),
           let obj = try? JSONDecoder().decode([String: String].self, from: data) {
            return obj
        }
        // One-time migration from the legacy Login Keychain store used before credentials.json.
        var migrated: [String: String] = [:]
        for account in legacyAccounts {
            if let secret = legacyKeychainSecret(account: account) {
                migrated[account] = secret
            }
        }
        if !migrated.isEmpty {
            writeMapLocked(migrated)
        }
        return migrated
    }

    private static func legacyKeychainSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let val = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !val.isEmpty else {
            return nil
        }
        return val
    }

    private static func writeMapLocked(_ dict: [String: String]) {
        let fm = FileManager.default
        let dir = BrainLauncher.supportDirectoryURL
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let data = try JSONEncoder().encode(dict)
            try data.write(to: storeURL, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
        } catch {
            NSLog("MiniSkydive: Failed to persist credentials: %@", error.localizedDescription)
        }
    }
}
