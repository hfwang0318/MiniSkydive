import Foundation

/// 实时语音识别事件：中间结果持续更新，每句话给出最终文本；`failed` / `ended` 表示监听结束。
enum LiveSpeechEvent: Equatable, Sendable {
    /// 当前这句话的实时中间结果（会持续变化，调用方应整体替换预览文本）
    case partial(String)
    /// 一句话的最终结果（持续监听模式下随后会自动开始听下一句）
    case final(String)
    /// 识别出错并已停止监听（中文可读文案）
    case failed(String)
    /// 监听已停止（手动结束、取消或出错收尾后）
    case ended
}

/// 实时语音输入抽象（持续监听，像 macOS 端 live voice listening 一样“开启后随时听”）。
/// iOS 自带识别用 `LiveSpeechRecognizer` 实现；云端 ASR 不支持实时流式，仍走 `ASRService` 文件转写。
@MainActor
protocol LiveSpeechRecognizing: AnyObject {
    /// 当前是否正在监听。
    var isListening: Bool { get }
    /// 当前输入音量（0…1，用于语音球随音量形变与脉动；不支持的实现返回 0）。
    var audioLevel: Double { get }
    /// 申请权限并开始持续监听；事件回调在主线程触发。启动失败抛错（中文可读）。
    func start(language: String, onEvent: @escaping @MainActor (LiveSpeechEvent) -> Void) async throws
    /// 结束监听：收尾当前这句话并输出 final，随后输出 ended（不再自动续听）。
    func finish()
    /// 立即停止监听并丢弃未收尾的结果（不触发事件）。
    func cancel()

    // 以下为可观测/偏置接口：声明为协议要求，确保通过 `LiveSpeechRecognizing` 存在类型访问时
    // 真正分派到具体识别器/测试替身；未实现的 conformer 由扩展默认实现兜底。
    /// 最近一次 partial 的平均置信度（0…1）；识别器/系统未提供时为 nil。
    var lastPartialConfidence: Double? { get }
    /// 最近一次 final 的平均置信度（0…1）；识别器/系统未提供时为 nil。
    var lastFinalConfidence: Double? { get }
    /// 当前生效的识别偏置词（contextualStrings）。
    var contextualStrings: [String] { get }
    /// 追加识别偏置词（App 名 / 支付词 / 商品词等），在下一次创建识别句请求时生效。
    func updateContextualStrings(_ extra: [String])
    /// 最近一次识别诊断事件（时间戳/文本摘要/置信度/来源/断句触发原因等）。
    var lastDiagnosticEvent: SpeechDiagnosticEvent? { get }
}

extension LiveSpeechRecognizing {
    /// 默认不提供音量（测试替身无需实现）。
    var audioLevel: Double { 0 }

    /// 最近一次 partial 的平均置信度（0…1）；识别器/系统未提供时为 nil（测试替身默认 nil）。
    var lastPartialConfidence: Double? { nil }

    /// 最近一次 final 的平均置信度（0…1）；识别器/系统未提供时为 nil（测试替身默认 nil）。
    var lastFinalConfidence: Double? { nil }

    /// 当前生效的识别偏置词（contextualStrings）；默认空。
    var contextualStrings: [String] { [] }

    /// 追加识别偏置词（App 名 / 支付词 / 商品词等），在下一次创建识别句请求时生效；默认无操作。
    func updateContextualStrings(_ extra: [String]) {}

    /// 最近一次识别诊断事件（时间戳/文本摘要/置信度/来源/断句触发原因等）；测试替身默认 nil。
    var lastDiagnosticEvent: SpeechDiagnosticEvent? { nil }
}
