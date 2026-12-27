import XCTest
@testable import MiniSkydiveIOS

final class ASRSettingsTests: XCTestCase {

    func testDefaultProviderIsSystemAndConfiguredWithoutCloudFields() {
        let settings = ASRSettings()
        XCTAssertEqual(settings.provider, .system, "默认使用 iOS 自带语音识别")
        XCTAssertTrue(settings.isConfigured, "iOS 自带识别无需 Base URL / API Key 即视为已配置")
        XCTAssertTrue(settings.autoStartTask, "默认识别到后立即开始任务")
        XCTAssertTrue(settings.earlyActionOnPartial, "默认识别到中间结果即抢先执行安全动作（对齐 macOS early_action_on_partial）")

        let emptyCloud = ASRSettings(provider: .system, enabled: true, baseURL: "", apiKey: "", model: "")
        XCTAssertTrue(emptyCloud.isConfigured, "provider 为 system 时云端字段留空也视为已配置")
    }

    func testOpenAICompatibleRequiresBaseURLAndModel() {
        let configured = ASRSettings(provider: .openAICompatible, enabled: true,
                                     baseURL: "https://asr.test/v1", apiKey: "", model: "whisper-1")
        XCTAssertTrue(configured.isConfigured)

        let missingBase = ASRSettings(provider: .openAICompatible, enabled: true,
                                      baseURL: "   ", apiKey: "k", model: "whisper-1")
        XCTAssertFalse(missingBase.isConfigured, "cloud 模式缺少 Base URL 不能视为已配置")

        let missingModel = ASRSettings(provider: .openAICompatible, enabled: true,
                                       baseURL: "https://asr.test/v1", apiKey: "k", model: "")
        XCTAssertFalse(missingModel.isConfigured, "cloud 模式缺少 Model 不能视为已配置")
    }

    func testLegacyJSONWithoutProviderDecodesToSystem() throws {
        let legacy = """
        {"enabled":true,"baseURL":"https://asr.test/v1","apiKey":"k","model":"whisper-1","language":"zh"}
        """
        let decoded = try JSONDecoder().decode(ASRSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.provider, .system, "旧版本存储没有 provider 字段时应默认使用 iOS 自带")
        XCTAssertTrue(decoded.enabled)
        XCTAssertEqual(decoded.baseURL, "https://asr.test/v1")
        XCTAssertEqual(decoded.model, "whisper-1")
        XCTAssertEqual(decoded.language, "zh")
        XCTAssertTrue(decoded.autoStartTask, "旧版本存储没有 autoStartTask 字段时默认开启识别到后立即开始任务")
        XCTAssertTrue(decoded.earlyActionOnPartial, "旧版本存储没有 earlyActionOnPartial 字段时默认开启 partial 抢先执行")
    }

    func testProviderRoundTripThroughCodable() throws {
        let original = ASRSettings(provider: .openAICompatible, enabled: true,
                                   baseURL: "https://asr.test/v1", apiKey: "k",
                                   model: "whisper-large-v3", language: "en", autoStartTask: false,
                                   earlyActionOnPartial: false)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ASRSettings.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.provider, .openAICompatible)
        XCTAssertFalse(decoded.autoStartTask)
        XCTAssertFalse(decoded.earlyActionOnPartial)
    }

    func testProviderDisplayNames() {
        XCTAssertEqual(ASRProvider.system.displayName, "iOS 自带")
        XCTAssertEqual(ASRProvider.openAICompatible.displayName, "OpenAI 兼容")
        XCTAssertEqual(ASRProvider.allCases, [.system, .openAICompatible])
    }

    // MARK: - 额外 contextualStrings 字段（兼容旧 JSON）

    func testExtraContextualStringsDefaultsEmptyAndRoundTrips() throws {
        let defaults = ASRSettings()
        XCTAssertEqual(defaults.extraContextualStrings, [])

        let legacy = """
        {"enabled":true,"baseURL":"https://asr.test/v1","apiKey":"k","model":"whisper-1","language":"zh","autoStartTask":true,"earlyActionOnPartial":true}
        """
        let decodedLegacy = try JSONDecoder().decode(ASRSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(decodedLegacy.extraContextualStrings, [], "旧 JSON 没有 extraContextualStrings 时默认为空数组")

        let withExtra = ASRSettings(provider: .system, enabled: true, language: "zh-CN",
                                    extraContextualStrings: ["粑粑柑", "扫呗"])
        let data = try JSONEncoder().encode(withExtra)
        let decoded = try JSONDecoder().decode(ASRSettings.self, from: data)
        XCTAssertEqual(decoded, withExtra)
        XCTAssertEqual(decoded.extraContextualStrings, ["粑粑柑", "扫呗"])
    }
}
