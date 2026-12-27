import XCTest
import Security
@testable import MiniSkydiveIOS

final class SettingsStoreTests: XCTestCase {

    private func makeSampleSettings(
        llmBase: String = "http://localhost:11434/v1",
        model: String = "qwen2.5-vl",
        keepAlive: Bool = false
    ) -> AppSettings {
        AppSettings(
            llm: LlmSettings(baseURL: llmBase, apiKey: "sk-sample-key", model: model, maxSteps: 30),
            asr: ASRSettings(
                enabled: true,
                baseURL: "https://asr.example.com/v1",
                apiKey: "asr-sample-key",
                model: "whisper-1",
                language: "en"
            ),
            ictrl: ICTRLSettings(baseURL: "http://192.168.1.2:8200"),
            keepAliveEnabled: keepAlive
        )
    }

    // MARK: - InMemorySettingsStore

    func testInMemoryStoreDefaultsAndRoundTrip() {
        let store = InMemorySettingsStore()
        XCTAssertEqual(store.load(), .default)
        XCTAssertEqual(store.stored, .default)

        let settings = makeSampleSettings()
        store.save(settings)
        XCTAssertEqual(store.load(), settings)
        XCTAssertEqual(store.stored, settings)

        let other = makeSampleSettings(llmBase: "https://api.openai.com/v1", model: "gpt-4o", keepAlive: true)
        store.save(other)
        XCTAssertEqual(store.load(), other)
    }

    func testInMemoryStoreInitWithCustomSettings() {
        let initial = makeSampleSettings()
        let store = InMemorySettingsStore(settings: initial)
        XCTAssertEqual(store.load(), initial)
        XCTAssertEqual(store.stored, initial)
    }

    // MARK: - KeychainSettingsStore

    func testKeychainStoreRoundTripAndUpdate() throws {
        let service = "ai.miniskydive.ios.settings.test.\(UUID().uuidString)"
        let account = "app-settings"
        defer { deleteKeychainItem(service: service, account: account) }

        let store = KeychainSettingsStore(service: service, account: account)
        let first = makeSampleSettings()
        store.save(first)

        // 若模拟器 Keychain 写入失败（例如缺少 entitlement，OSStatus -34018），按约定跳过而不是误报失败。
        var rawItem: CFTypeRef?
        let rawStatus = SecItemCopyMatching(
            rawKeychainQuery(service: service, account: account) as CFDictionary,
            &rawItem
        )
        if rawStatus != errSecSuccess {
            throw XCTSkip("模拟器 Keychain 不可用（写入后读取 OSStatus \(rawStatus)），跳过 Keychain 往返测试")
        }
        XCTAssertEqual(store.load(), first, "保存后应读回相同设置")

        // 再次保存同一 service/account，走 SecItemUpdate 分支。
        let second = makeSampleSettings(
            llmBase: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            keepAlive: true
        )
        store.save(second)
        XCTAssertEqual(store.load(), second, "二次保存应覆盖旧值")
        XCTAssertNotEqual(second, first)

        // 新实例读取同一 service/account，验证真实持久化而非内存缓存。
        let reloaded = KeychainSettingsStore(service: service, account: account).load()
        XCTAssertEqual(reloaded, second, "新 store 实例应读到已持久化的设置")
    }

    func testKeychainStoreMissingItemFallsBackToDefault() {
        let service = "ai.miniskydive.ios.settings.missing.\(UUID().uuidString)"
        let account = "app-settings"
        defer { deleteKeychainItem(service: service, account: account) }
        let store = KeychainSettingsStore(service: service, account: account)
        XCTAssertEqual(store.load(), .default)
    }

    func testKeychainStoreCorruptDataFallsBackToDefault() throws {
        let service = "ai.miniskydive.ios.settings.corrupt.\(UUID().uuidString)"
        let account = "app-settings"
        defer { deleteKeychainItem(service: service, account: account) }

        let status = writeRawKeychainItem(Data("not-valid-json{{{".utf8), service: service, account: account)
        if status != errSecSuccess {
            throw XCTSkip("模拟器 Keychain 写入不可用（OSStatus \(status)），跳过损坏数据回退测试")
        }
        let store = KeychainSettingsStore(service: service, account: account)
        XCTAssertEqual(store.load(), .default, "解码失败应回退到 AppSettings.default")
    }

    func testKeychainStoreToleratesPartialJSON() throws {
        // W1 的 Codable 容错：旧版本/缺字段的 JSON 仍应尽量解码并补默认值。
        let service = "ai.miniskydive.ios.settings.partial.\(UUID().uuidString)"
        let account = "app-settings"
        defer { deleteKeychainItem(service: service, account: account) }

        let partial = Data("{\"llm\":{\"baseURL\":\"https://custom.example/v1\",\"model\":\"m\"}}".utf8)
        let status = writeRawKeychainItem(partial, service: service, account: account)
        if status != errSecSuccess {
            throw XCTSkip("模拟器 Keychain 写入不可用（OSStatus \(status)），跳过缺字段兼容测试")
        }
        let loaded = KeychainSettingsStore(service: service, account: account).load()
        XCTAssertEqual(loaded.llm.baseURL, "https://custom.example/v1")
        XCTAssertEqual(loaded.llm.model, "m")
        XCTAssertEqual(loaded.llm.maxSteps, 24, "缺省字段应回退默认值")
        XCTAssertEqual(loaded.asr, AppSettings.default.asr)
        XCTAssertEqual(loaded.ictrl, AppSettings.default.ictrl)
        XCTAssertTrue(loaded.keepAliveEnabled)
    }
}

// MARK: - Keychain test helpers

private func rawKeychainQuery(service: String, account: String) -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne
    ]
}

private func deleteKeychainItem(service: String, account: String) {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ]
    SecItemDelete(query as CFDictionary)
}

private func writeRawKeychainItem(_ data: Data, service: String, account: String) -> OSStatus {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecValueData as String: data,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    ]
    return SecItemAdd(query as CFDictionary, nil)
}
