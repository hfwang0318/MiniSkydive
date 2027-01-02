import Foundation

public struct HTTPVisionPreset: Identifiable {
    public let id: String
    public let name: String
    public let baseURL: String
    public let model: String

    public static let all: [Self] = [
        .init(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
        .init(id: "gemini", name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash"),
        .init(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", model: "openai/gpt-4o-mini"),
    ]

    public static func matching(_ query: String) -> [Self] {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        return all.filter { preset in
            words.allSatisfy { word in
                [preset.id, preset.name, preset.model, preset.baseURL]
                    .contains { $0.localizedCaseInsensitiveContains(String(word)) }
            }
        }
    }
}

public struct VisionCredentialDestination: Equatable {
    private let dialect: String
    private let baseURL: String

    public init(dialect: String, baseURL: String) {
        self.dialect = dialect
        self.baseURL = baseURL.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
    }

    public func requiresCredentialDecision(
        previous: Self?, hasSavedToken: Bool, hasReplacement: Bool, clearsToken: Bool
    ) -> Bool {
        hasSavedToken && previous != self && !hasReplacement && !clearsToken
    }
}
