import Foundation
import Observation

/// 侧边栏设置编辑草稿：从 `AppModel.settings` 初始化，文本输入失焦 / 提交 / 关闭时 `commit()` 写回，
/// 开关与步进器通过专门方法即时提交并持久化（与旧设置页行为一致，逻辑独立于 SwiftUI 便于单测）。
@MainActor
@Observable
final class SettingsEditor {
    /// 正在编辑的草稿。
    var draft: AppSettings
    @ObservationIgnored private let model: AppModel

    init(model: AppModel) {
        self.model = model
        self.draft = model.settings
    }

    /// 重新载入模型最新设置（打开侧边栏时调用，丢弃未提交的旧草稿）。
    func reload() {
        draft = model.settings
    }

    /// 提交草稿：由 `AppModel.saveSettings` 清洗、持久化并同步到运行中的组件。
    func commit() {
        model.saveSettings(draft)
    }

    /// 最大步数（2…48 即时生效）。
    func setMaxSteps(_ value: Int) {
        draft.llm.maxSteps = min(max(value, 2), 48)
        commit()
    }

    /// 启用/停用语音识别（即时生效；关闭时若正在聆听会停止并关闭语音）。
    func setASREnabled(_ enabled: Bool) {
        draft.asr.enabled = enabled
        commit()
    }

    /// 切换语音识别方式（选 iOS 自带且 Language 为空时补默认 zh-CN）。
    func setASRProvider(_ provider: ASRProvider) {
        draft.asr.provider = provider
        if provider == .system,
           draft.asr.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.asr.language = "zh-CN"
        }
        commit()
    }

    /// 识别到后是否立即开始任务（即时生效）。
    func setAutoStartTask(_ enabled: Bool) {
        draft.asr.autoStartTask = enabled
        commit()
    }

    /// 说到一半是否允许 partial 抢先执行即时快路径/准备动作（即时生效）。
    func setEarlyActionOnPartial(_ enabled: Bool) {
        draft.asr.earlyActionOnPartial = enabled
        commit()
    }

    /// 静音音频后台保活开关（即时生效，AppModel 会启停保活）。
    func setKeepAliveEnabled(_ enabled: Bool) {
        draft.keepAliveEnabled = enabled
        commit()
    }

    /// 语音球开启/关闭时是否自动拉起/停止 iCTRL（即时生效并持久化）。
    func setAutoLaunchICTRLEnabled(_ enabled: Bool) {
        draft.autoLaunchICTRLEnabled = enabled
        commit()
    }
}
