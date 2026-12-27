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

    func testSuspendAndResumeAreSafeWhenNotStarted() {
        let recognizer = LiveSpeechRecognizer()
        recognizer.suspend()
        XCTAssertFalse(recognizer.isListening)
        XCTAssertFalse(recognizer.resume(), "未在监听时 resume 应返回 false")
        recognizer.cancel()
        XCTAssertFalse(recognizer.isListening)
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
