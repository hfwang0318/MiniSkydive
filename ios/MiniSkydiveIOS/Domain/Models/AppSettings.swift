import Foundation

private extension String {
    var trimmedSettings: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct LlmSettings: Codable, Equatable, Sendable {
    var baseURL: String = "https://api.openai.com/v1"
    var apiKey: String = ""
    var model: String = ""
    var maxSteps: Int = 24

    var isConfigured: Bool {
        // Base URL 与 Model 去空白后非空即视为已配置（本地 Ollama 等可无 API Key）
        !baseURL.trimmedSettings.isEmpty && !model.trimmedSettings.isEmpty
    }

    init(baseURL: String = "https://api.openai.com/v1",
         apiKey: String = "",
         model: String = "",
         maxSteps: Int = 24) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.maxSteps = maxSteps
    }

    enum CodingKeys: String, CodingKey { case baseURL, apiKey, model, maxSteps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LlmSettings()
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? defaults.apiKey
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps) ?? defaults.maxSteps
    }
}

struct ASRSettings: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var baseURL: String = "https://api.openai.com/v1"
    var apiKey: String = ""
    var model: String = "whisper-1"
    var language: String = "zh"

    var isConfigured: Bool {
        !baseURL.trimmedSettings.isEmpty && !model.trimmedSettings.isEmpty
    }

    init(enabled: Bool = false,
         baseURL: String = "https://api.openai.com/v1",
         apiKey: String = "",
         model: String = "whisper-1",
         language: String = "zh") {
        self.enabled = enabled
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.language = language
    }

    enum CodingKeys: String, CodingKey { case enabled, baseURL, apiKey, model, language }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ASRSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? defaults.apiKey
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? defaults.language
    }
}

struct ICTRLSettings: Codable, Equatable, Sendable {
    var baseURL: String = "http://127.0.0.1:8200"

    init(baseURL: String = "http://127.0.0.1:8200") {
        self.baseURL = baseURL
    }

    enum CodingKeys: String, CodingKey { case baseURL }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "http://127.0.0.1:8200"
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    var llm: LlmSettings = LlmSettings()
    var asr: ASRSettings = ASRSettings()
    var ictrl: ICTRLSettings = ICTRLSettings()
    var keepAliveEnabled: Bool = true

    static let `default` = AppSettings()

    init(llm: LlmSettings = LlmSettings(),
         asr: ASRSettings = ASRSettings(),
         ictrl: ICTRLSettings = ICTRLSettings(),
         keepAliveEnabled: Bool = true) {
        self.llm = llm
        self.asr = asr
        self.ictrl = ictrl
        self.keepAliveEnabled = keepAliveEnabled
    }

    enum CodingKeys: String, CodingKey { case llm, asr, ictrl, keepAliveEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings.default
        llm = try c.decodeIfPresent(LlmSettings.self, forKey: .llm) ?? defaults.llm
        asr = try c.decodeIfPresent(ASRSettings.self, forKey: .asr) ?? defaults.asr
        ictrl = try c.decodeIfPresent(ICTRLSettings.self, forKey: .ictrl) ?? defaults.ictrl
        keepAliveEnabled = try c.decodeIfPresent(Bool.self, forKey: .keepAliveEnabled) ?? defaults.keepAliveEnabled
    }
}
