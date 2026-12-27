import Speech
import XCTest
@testable import MiniSkydiveIOS

final class SystemSpeechASRClientTests: XCTestCase {

    private func systemSettings(language: String = "zh-CN") -> ASRSettings {
        ASRSettings(provider: .system, enabled: true, language: language)
    }

    // MARK: - 语言代码归一化

    func testNormalizedLocaleExpandsShorthandLanguages() {
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale(""), "zh-CN")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("   "), "zh-CN")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("zh"), "zh-CN")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("ZH"), "zh-CN")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("zh_CN"), "zh-CN")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("zh-Hans"), "zh-CN")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("zh-Hant"), "zh-TW")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("zh_TW"), "zh-TW")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("zh-HK"), "zh-HK")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("en"), "en-US")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("en_US"), "en-US")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale("ja-JP"), "ja-JP")
        XCTAssertEqual(SystemSpeechASRClient.normalizedLocale(" fr_FR "), "fr-FR")
    }

    // MARK: - 错误路径（不依赖真实语音服务）

    func testEmptyAudioThrowsEmptyResponse() async {
        let client = SystemSpeechASRClient(
            recognizerFactory: { SFSpeechRecognizer(locale: $0) },
            authorizationRequester: { $0(.authorized) }
        )
        do {
            _ = try await client.transcribe(audio: Data(), filename: "task.m4a", settings: systemSettings())
            XCTFail("空音频应失败")
        } catch let error as ASRError {
            XCTAssertEqual(error, .emptyResponse("没有录到声音"))
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
    }

    func testDeniedAuthorizationThrowsPermissionDenied() async {
        let client = SystemSpeechASRClient(
            recognizerFactory: { SFSpeechRecognizer(locale: $0) },
            authorizationRequester: { $0(.denied) }
        )
        do {
            _ = try await client.transcribe(audio: Data([0x01, 0x02, 0x03]), filename: "task.m4a", settings: systemSettings())
            XCTFail("未授权应失败")
        } catch let error as ASRError {
            XCTAssertEqual(error, .permissionDenied)
            XCTAssertTrue(error.localizedDescription.contains("语音识别权限"))
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
    }

    func testUnsupportedLocaleWhenRecognizerMissingThrowsUnavailable() async {
        let client = SystemSpeechASRClient(
            recognizerFactory: { _ in nil },
            authorizationRequester: { $0(.authorized) }
        )
        do {
            _ = try await client.transcribe(audio: Data([0x01]), filename: "task.m4a",
                                            settings: systemSettings(language: "xx-XX"))
            XCTFail("无法创建识别器应失败")
        } catch let error as ASRError {
            guard case .unavailable(let reason) = error else {
                return XCTFail("应为 unavailable，实际：\(error)")
            }
            XCTAssertTrue(reason.contains("xx-XX"))
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
    }

    // MARK: - RoutingASRClient 路由

    private final class StubASR: ASRService, @unchecked Sendable {
        let tag: String
        private(set) var callCount = 0
        private(set) var lastSettings: ASRSettings?

        init(tag: String) { self.tag = tag }

        func transcribe(audio: Data, filename: String, settings: ASRSettings) async throws -> String {
            callCount += 1
            lastSettings = settings
            return "\(tag):\(filename):\(audio.count)"
        }
    }

    func testRoutingSendsSystemProviderToSystemService() async throws {
        let system = StubASR(tag: "system")
        let cloud = StubASR(tag: "cloud")
        let router = RoutingASRClient(system: system, openAICompatible: cloud)
        let settings = systemSettings()

        let text = try await router.transcribe(audio: Data([1, 2]), filename: "task.m4a", settings: settings)

        XCTAssertEqual(text, "system:task.m4a:2")
        XCTAssertEqual(system.callCount, 1)
        XCTAssertEqual(cloud.callCount, 0, "system provider 不应调用云端 ASR")
        XCTAssertEqual(system.lastSettings, settings)
    }

    func testRoutingSendsOpenAICompatibleProviderToCloudService() async throws {
        let system = StubASR(tag: "system")
        let cloud = StubASR(tag: "cloud")
        let router = RoutingASRClient(system: system, openAICompatible: cloud)
        let settings = ASRSettings(provider: .openAICompatible, enabled: true,
                                   baseURL: "https://asr.test/v1", apiKey: "k", model: "whisper-1", language: "zh")

        let text = try await router.transcribe(audio: Data([1, 2, 3]), filename: "task.m4a", settings: settings)

        XCTAssertEqual(text, "cloud:task.m4a:3")
        XCTAssertEqual(cloud.callCount, 1)
        XCTAssertEqual(system.callCount, 0, "openAICompatible provider 不应调用系统 ASR")
    }
}
