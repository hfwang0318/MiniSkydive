import Foundation
import Security

/// One pairing record: the 32-byte iCTRL token key K for a device.
struct ICTRLTokenRecord: Codable, Equatable, Sendable {
    var deviceID: String
    var tokenID: String
    var keyHex: String
    var clientName: String
    var expiresAt: Date?
    var baseURL: String
    var pairedAt: Date
}

protocol ICTRLTokenStore {
    func load(deviceID: String) -> ICTRLTokenRecord?
    func save(_ record: ICTRLTokenRecord)
    func delete(deviceID: String)
}

/// Keychain-backed store (generic password, one item per deviceID).
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so the key is readable in
/// the background while the phone is locked, and never leaves this device.
final class KeychainTokenStore: ICTRLTokenStore, @unchecked Sendable {
    static let defaultService = "ai.miniskydive.ios.ictrl-token"

    private let service: String
    private let lock = NSLock()

    init(service: String = KeychainTokenStore.defaultService) {
        self.service = service
    }

    func load(deviceID: String) -> ICTRLTokenRecord? {
        lock.lock()
        defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(ICTRLTokenRecord.self, from: data)
    }

    func save(_ record: ICTRLTokenRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        lock.lock()
        defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: record.deviceID,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecDuplicateItem {
                // A racing writer inserted the item in between: fall back to update.
                status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            }
        }
        if status != errSecSuccess {
            // Best effort: a lost keychain write just means the user re-pairs.
            NSLog("[ICTRLTokenStore] keychain save failed: %d", status)
        }
    }

    func delete(deviceID: String) {
        lock.lock()
        defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Thread-safe in-memory store for tests and previews.
final class InMemoryTokenStore: ICTRLTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: ICTRLTokenRecord]

    init(records: [ICTRLTokenRecord] = []) {
        var map: [String: ICTRLTokenRecord] = [:]
        for record in records { map[record.deviceID] = record }
        self.records = map
    }

    func load(deviceID: String) -> ICTRLTokenRecord? {
        lock.lock()
        defer { lock.unlock() }
        return records[deviceID]
    }

    func save(_ record: ICTRLTokenRecord) {
        lock.lock()
        defer { lock.unlock() }
        records[record.deviceID] = record
    }

    func delete(deviceID: String) {
        lock.lock()
        defer { lock.unlock() }
        records.removeValue(forKey: deviceID)
    }

    /// Snapshot of all records (tests/debug UI).
    var allRecords: [ICTRLTokenRecord] {
        lock.lock()
        defer { lock.unlock() }
        return Array(records.values)
    }
}
