import MiniSkydiveKit
import Testing

struct HTTPVisionPresetTests {
    @Test func filtersByProviderModelAndEndpoint() {
        #expect(HTTPVisionPreset.matching("  ").count == HTTPVisionPreset.all.count)
        #expect(HTTPVisionPreset.matching("GOOGLE flash").map(\.id) == ["gemini"])
        #expect(HTTPVisionPreset.matching("openrouter.ai").map(\.id) == ["openrouter"])
        #expect(HTTPVisionPreset.matching("no-matching-provider").isEmpty)
    }

    @Test func requiresExplicitCredentialDecisionWhenSwitching() {
        let original = VisionCredentialDestination(dialect: "deepseek", baseURL: "https://api.openai.com/v1/")
        let same = VisionCredentialDestination(dialect: "deepseek", baseURL: "https://api.openai.com/v1")
        let other = VisionCredentialDestination(dialect: "deepseek", baseURL: "https://openrouter.ai/api/v1")
        let realtime = VisionCredentialDestination(dialect: "openai_realtime", baseURL: "https://api.openai.com/v1")
        #expect(!same.requiresCredentialDecision(previous: original, hasSavedToken: true, hasReplacement: false, clearsToken: false))
        #expect(other.requiresCredentialDecision(previous: original, hasSavedToken: true, hasReplacement: false, clearsToken: false))
        #expect(realtime.requiresCredentialDecision(previous: original, hasSavedToken: true, hasReplacement: false, clearsToken: false))
        #expect(other.requiresCredentialDecision(previous: nil, hasSavedToken: true, hasReplacement: false, clearsToken: false))
        #expect(!other.requiresCredentialDecision(previous: original, hasSavedToken: false, hasReplacement: false, clearsToken: false))
        #expect(!other.requiresCredentialDecision(previous: original, hasSavedToken: true, hasReplacement: true, clearsToken: false))
        #expect(!other.requiresCredentialDecision(previous: original, hasSavedToken: true, hasReplacement: false, clearsToken: true))
    }
}
