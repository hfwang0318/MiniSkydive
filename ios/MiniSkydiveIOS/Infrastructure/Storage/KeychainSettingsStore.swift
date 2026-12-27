import Foundation
import Security

/// 把整个 `AppSettings` JSON 存为 Keychain generic password。
/// - `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`：设备解锁过一次后后台也可读取，且不随备份迁移；
/// - 读不到 / 解码失败回退 `AppSettings.default`；保存失败静默不崩溃（只记录日志）。
/// - service/account 与 iCTRL token store 区分，避免互相覆盖。
final class KeychainSettingsStore: SettingsRepository {
    private let service: String
    private let account: String
    private let lock = NSLock()

    init(service: String = "ai.miniskydive.ios.settings", account: String = "app-settings") {
        self.service = service
        self.account = account
    }

    func load() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                NSLog("[KeychainSettingsStore] load failed: OSStatus %d", status)
            }
            return .default
        }
        guard let data = item as? Data else {
            NSLog("[KeychainSettingsStore] load returned unexpected item type")
            return .default
        }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            NSLog("[KeychainSettingsStore] decode failed: %@", String(describing: error))
            return .default
        }
    }

    func save(_ settings: AppSettings) {
        lock.lock()
        defer { lock.unlock() }

        let data: Data
        do {
            data = try JSONEncoder().encode(settings)
        } catch {
            NSLog("[KeychainSettingsStore] encode failed: %@", String(describing: error))
            return
        }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("[KeychainSettingsStore] save failed: OSStatus %d", status)
        }
    }
}

/// 内存设置存储，线程安全；供测试、预览或降级使用。
final class InMemorySettingsStore: SettingsRepository {
    private let lock = NSLock()
    private var value: AppSettings

    init(settings: AppSettings = .default) {
        self.value = settings
    }

    /// 当前保存的设置（只读快照）。
    var stored: AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func load() -> AppSettings {
        stored
    }

    func save(_ settings: AppSettings) {
        lock.lock()
        value = settings
        lock.unlock()
    }
}
