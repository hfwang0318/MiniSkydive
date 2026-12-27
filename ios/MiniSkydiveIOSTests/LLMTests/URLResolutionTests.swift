import XCTest
@testable import MiniSkydiveIOS

final class URLResolutionTests: XCTestCase {

    // MARK: - Chat Completions

    func testChatCompletionsEmptyBaseFallsBackToOpenAI() {
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "   \n\t ")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
    }

    func testChatCompletionsAppendsToVersionedBase() {
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://api.openai.com/v1")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://api.openai.com/v1/")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://api.openai.com/v1///")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "  https://api.openai.com/v1  ")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
    }

    func testChatCompletionsKeepsExistingEndpoint() {
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://api.openai.com/v1/chat/completions")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://api.openai.com/v1/chat/completions/")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://proxy.example.com/openai/chat/completions")?.absoluteString,
            "https://proxy.example.com/openai/chat/completions"
        )
    }

    func testChatCompletionsHostWithoutPathGetsV1() {
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "http://192.168.1.5:11434")?.absoluteString,
            "http://192.168.1.5:11434/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "http://localhost:11434")?.absoluteString,
            "http://localhost:11434/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://api.openai.com")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
    }

    func testChatCompletionsLocalVersionedBaseWithTrailingSlash() {
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "http://localhost:11434/v1/")?.absoluteString,
            "http://localhost:11434/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleClient.resolveChatCompletionsURL(base: "https://proxy.example.com/openai/")?.absoluteString,
            "https://proxy.example.com/openai/chat/completions"
        )
    }

    func testChatCompletionsInvalidInputReturnsNil() {
        XCTAssertNil(OpenAICompatibleClient.resolveChatCompletionsURL(base: "not a valid url"))
        XCTAssertNil(OpenAICompatibleClient.resolveChatCompletionsURL(base: "ht!tp://%%%"))
        XCTAssertNil(OpenAICompatibleClient.resolveChatCompletionsURL(base: "http://"))
        XCTAssertNil(OpenAICompatibleClient.resolveChatCompletionsURL(base: "://missing-scheme"))
        XCTAssertNil(OpenAICompatibleClient.resolveChatCompletionsURL(base: "api.openai.com/v1"))
    }

    // MARK: - Audio Transcriptions

    func testAudioTranscriptionsEmptyBaseFallsBackToOpenAI() {
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "")?.absoluteString,
            "https://api.openai.com/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: " \n ")?.absoluteString,
            "https://api.openai.com/v1/audio/transcriptions"
        )
    }

    func testAudioTranscriptionsAppendsToVersionedBase() {
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "https://api.openai.com/v1")?.absoluteString,
            "https://api.openai.com/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "https://api.openai.com/v1/")?.absoluteString,
            "https://api.openai.com/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "http://localhost:11434/v1/")?.absoluteString,
            "http://localhost:11434/v1/audio/transcriptions"
        )
    }

    func testAudioTranscriptionsKeepsExistingEndpoint() {
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "https://api.siliconflow.cn/v1/audio/transcriptions")?.absoluteString,
            "https://api.siliconflow.cn/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "https://api.openai.com/v1/audio/transcriptions/")?.absoluteString,
            "https://api.openai.com/v1/audio/transcriptions"
        )
    }

    func testAudioTranscriptionsHostWithoutPathGetsV1() {
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "http://192.168.1.5:11434")?.absoluteString,
            "http://192.168.1.5:11434/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "https://proxy.example.com/openai")?.absoluteString,
            "https://proxy.example.com/openai/audio/transcriptions"
        )
    }

    func testAudioTranscriptionsInvalidInputReturnsNil() {
        XCTAssertNil(OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "not a valid url"))
        XCTAssertNil(OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "ht!tp://%%%"))
        XCTAssertNil(OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "http://"))
        XCTAssertNil(OpenAICompatibleASRClient.resolveAudioTranscriptionsURL(baseOrEndpoint: "asr.example.com/v1"))
    }
}
