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

/// 语音识别提供方：iOS 自带（Speech 框架，设备端优先、无需配置）或 OpenAI 兼容云端服务。
enum ASRProvider: String, Codable, CaseIterable, Equatable, Sendable {
    case system
    case openAICompatible

    var displayName: String {
        switch self {
        case .system: return "iOS 自带"
        case .openAICompatible: return "OpenAI 兼容"
        }
    }
}

struct ASRSettings: Codable, Equatable, Sendable {
    var provider: ASRProvider = .system
    var enabled: Bool = false
    var baseURL: String = "https://api.openai.com/v1"
    var apiKey: String = ""
    var model: String = "whisper-1"
    var language: String = "zh"
    /// 实时监听识别到一句话后立即把它作为任务目标开始执行（仅 iOS 自带实时监听有效；手动暂停监听时不触发）。
    var autoStartTask: Bool = true
    /// 语音还没说完（partial）就抢先执行安全动作，对齐 macOS 的 partial early action：
    /// 明确的开 App / URL / 回桌面等走零模型即时快路径；其余安全准备动作交给快模型输出一条可逆指令。
    var earlyActionOnPartial: Bool = true
    /// 追加到 iOS 自带实时识别 `contextualStrings` 的额外词表（App 名 / 支付词 / 商品词等）；
    /// 内置默认词表见 `LiveSpeechRecognizer.defaultContextualStrings`，这里只放用户自定义补充。
    var extraContextualStrings: [String] = []

    var isConfigured: Bool {
        switch provider {
        case .system:
            // iOS 自带语音识别无需地址/密钥；权限在首次使用时由系统弹窗申请
            return true
        case .openAICompatible:
            return !baseURL.trimmedSettings.isEmpty && !model.trimmedSettings.isEmpty
        }
    }

    init(provider: ASRProvider = .system,
         enabled: Bool = false,
         baseURL: String = "https://api.openai.com/v1",
         apiKey: String = "",
         model: String = "whisper-1",
         language: String = "zh",
         autoStartTask: Bool = true,
         earlyActionOnPartial: Bool = true,
         extraContextualStrings: [String] = []) {
        self.provider = provider
        self.enabled = enabled
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.language = language
        self.autoStartTask = autoStartTask
        self.earlyActionOnPartial = earlyActionOnPartial
        self.extraContextualStrings = extraContextualStrings
    }

    enum CodingKeys: String, CodingKey {
        case provider, enabled, baseURL, apiKey, model, language, autoStartTask, earlyActionOnPartial
        case extraContextualStrings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ASRSettings()
        // 旧版本存储没有 provider 字段：默认切到 iOS 自带（无需云端密钥即可用）
        provider = try c.decodeIfPresent(ASRProvider.self, forKey: .provider) ?? defaults.provider
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? defaults.apiKey
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? defaults.language
        autoStartTask = try c.decodeIfPresent(Bool.self, forKey: .autoStartTask) ?? defaults.autoStartTask
        earlyActionOnPartial = try c.decodeIfPresent(Bool.self, forKey: .earlyActionOnPartial)
            ?? defaults.earlyActionOnPartial
        extraContextualStrings = try c.decodeIfPresent([String].self, forKey: .extraContextualStrings)
            ?? defaults.extraContextualStrings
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
    /// 语音球开启语音前自动检测并拉起 iCTRL（`ictrl://start` + 等待就绪），关闭语音时尝试优雅停止 iCTRL（需已配对）。
    /// 关闭后仅手动在侧边栏启动/停止，不会随语音开关联动。
    var autoLaunchICTRLEnabled: Bool = true

    static let `default` = AppSettings()

    init(llm: LlmSettings = LlmSettings(),
         asr: ASRSettings = ASRSettings(),
         ictrl: ICTRLSettings = ICTRLSettings(),
         keepAliveEnabled: Bool = true,
         autoLaunchICTRLEnabled: Bool = true) {
        self.llm = llm
        self.asr = asr
        self.ictrl = ictrl
        self.keepAliveEnabled = keepAliveEnabled
        self.autoLaunchICTRLEnabled = autoLaunchICTRLEnabled
    }

    enum CodingKeys: String, CodingKey { case llm, asr, ictrl, keepAliveEnabled, autoLaunchICTRLEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings.default
        llm = try c.decodeIfPresent(LlmSettings.self, forKey: .llm) ?? defaults.llm
        asr = try c.decodeIfPresent(ASRSettings.self, forKey: .asr) ?? defaults.asr
        ictrl = try c.decodeIfPresent(ICTRLSettings.self, forKey: .ictrl) ?? defaults.ictrl
        keepAliveEnabled = try c.decodeIfPresent(Bool.self, forKey: .keepAliveEnabled) ?? defaults.keepAliveEnabled
        autoLaunchICTRLEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoLaunchICTRLEnabled) ?? defaults.autoLaunchICTRLEnabled
    }
}
