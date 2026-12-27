import Speech
import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class LiveSpeechRecognizerTests: XCTestCase {

    private func makeRecognizer(
        speechStatus: SFSpeechRecognizerAuthorizationStatus = .authorized,
        micGranted: Bool = true,
        recognizerMissing: Bool = false
    ) -> LiveSpeechRecognizer {
        LiveSpeechRecognizer(
            recognizerFactory: { locale in
                recognizerMissing ? nil : SFSpeechRecognizer(locale: locale)
            },
            speechAuthorizationRequester: { handler in handler(speechStatus) },
            microphonePermissionRequester: { handler in handler(micGranted) },
            audioEngineFactory: { AVAudioEngine() }
        )
    }

    func testInitialStateIsNotListeningAndCancelIsSafe() {
        let recognizer = LiveSpeechRecognizer()
        XCTAssertFalse(recognizer.isListening)
        recognizer.cancel()
        recognizer.cancel()
        recognizer.finish()
        XCTAssertFalse(recognizer.isListening)
    }

    func testNormalizedAudioLevelMapsRMSLogarithmically() {
        // 安静环境 / 无声 → 0
        XCTAssertEqual(LiveSpeechRecognizer.normalizedAudioLevel(rms: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(LiveSpeechRecognizer.normalizedAudioLevel(rms: 0.0005), 0, accuracy: 0.0001)
        // 正常说话（RMS ≈ 0.02）应落在可见中段，而不是被线性映射压得很低
        let conversational = LiveSpeechRecognizer.normalizedAudioLevel(rms: 0.02)
        XCTAssertGreaterThan(conversational, 0.35)
        XCTAssertLessThan(conversational, 0.65)
        // 较大声音接近 1，并钳制到 0…1
        XCTAssertGreaterThan(LiveSpeechRecognizer.normalizedAudioLevel(rms: 0.12), 0.8)
        XCTAssertLessThanOrEqual(LiveSpeechRecognizer.normalizedAudioLevel(rms: 2.0), 1.0)
        XCTAssertGreaterThanOrEqual(LiveSpeechRecognizer.normalizedAudioLevel(rms: -1.0), 0.0)
        XCTAssertGreaterThan(
            LiveSpeechRecognizer.normalizedAudioLevel(rms: 0.08),
            LiveSpeechRecognizer.normalizedAudioLevel(rms: 0.01),
            "声音越大映射值越高"
        )
    }

    func testUnsupportedLocaleWhenRecognizerMissingThrowsUnavailable() async {
        let recognizer = makeRecognizer(recognizerMissing: true)
        do {
            try await recognizer.start(language: "xx-XX") { _ in }
            XCTFail("无法创建识别器应失败")
        } catch let error as ASRError {
            guard case .unavailable(let reason) = error else {
                return XCTFail("应为 unavailable，实际：\(error)")
            }
            XCTAssertTrue(reason.contains("xx-XX"))
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
        XCTAssertFalse(recognizer.isListening)
    }

    func testDeniedSpeechAuthorizationThrowsPermissionDenied() async {
        let recognizer = makeRecognizer(speechStatus: .denied)
        do {
            try await recognizer.start(language: "zh-CN") { _ in }
            XCTFail("未授权语音识别应失败")
        } catch let error as ASRError {
            XCTAssertEqual(error, .permissionDenied)
            XCTAssertTrue(error.localizedDescription.contains("语音识别权限"))
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
        XCTAssertFalse(recognizer.isListening)
    }

    func testDeniedMicrophoneThrowsMicrophoneDenied() async {
        let recognizer = makeRecognizer(speechStatus: .authorized, micGranted: false)
        do {
            try await recognizer.start(language: "zh-CN") { _ in }
            XCTFail("未授权麦克风应失败")
        } catch let error as ASRError {
            XCTAssertEqual(error, .microphoneDenied)
            XCTAssertTrue(error.localizedDescription.contains("麦克风权限"))
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
        XCTAssertFalse(recognizer.isListening)
    }

    func testRestrictedSpeechAuthorizationThrowsPermissionDenied() async {
        let recognizer = makeRecognizer(speechStatus: .restricted)
        do {
            try await recognizer.start(language: "zh") { _ in }
            XCTFail("受限状态应失败")
        } catch let error as ASRError {
            XCTAssertEqual(error, .permissionDenied)
        } catch {
            XCTFail("应抛出 ASRError，实际：\(error)")
        }
    }
}
