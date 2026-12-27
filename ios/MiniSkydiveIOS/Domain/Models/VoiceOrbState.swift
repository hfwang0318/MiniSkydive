import Foundation

/// 主页语音球的展示阶段（纯值类型，不依赖 SwiftUI，便于单元测试）。
///
/// 阶段由 `AppModel.voiceOrbPresentation` 根据语音开关、监听状态、任务阶段与终态保持期派生：
/// - `standby`：待命（语音关闭、无任务），球体静止；
/// - `starting` / `listening`：正在开启监听 / 持续聆听中（球体播放呼吸、流光与波形动画）；
/// - `thinking` / `acting`：任务思考（含验证结果、识别语音、停止中）/ 正在执行屏幕动作；
/// - `completed` / `failed` / `stopped`：任务终态（完成 / 失败 / 已停止），球体静止并切换状态色。
enum VoiceOrbPhase: String, Equatable, Sendable, CaseIterable {
    case standby
    case starting
    case listening
    case thinking
    case acting
    case completed
    case failed
    case stopped

    /// 是否为进行中阶段（球体播放动画）。
    var isActive: Bool {
        switch self {
        case .starting, .listening, .thinking, .acting:
            return true
        case .standby, .completed, .failed, .stopped:
            return false
        }
    }

    /// 是否表示语音监听正在开启 / 进行中。
    var isVoicePhase: Bool {
        self == .starting || self == .listening
    }

    /// 语音球状态的无障碍短标签（也用于测试断言）。
    var shortLabel: String {
        switch self {
        case .standby: return "待命"
        case .starting: return "开启"
        case .listening: return "聆听"
        case .thinking: return "思考"
        case .acting: return "执行"
        case .completed: return "完成"
        case .failed: return "失败"
        case .stopped: return "停止"
        }
    }
}

/// 主页语音球的完整展示信息（阶段 + 主标题 + 一行说明/错误原因）。
struct VoiceOrbPresentation: Equatable, Sendable {
    var phase: VoiceOrbPhase
    var title: String
    var detail: String

    /// 是否播放进行中动画（已内置「减弱动态效果」由视图层再判断）。
    var isAnimating: Bool { phase.isActive }
}
