import Foundation

/// 截图角色：普通决策帧或慢校验/反思帧（校验帧不受 6 张决策帧上限淘汰）。
enum TaskScreenshotRole: String, Codable, Equatable, Sendable {
    case decision
    case verification
}

/// 新存储接口返回的截图信息：同时包含准确的原图尺寸与实际存档（缩略图）尺寸及原图证据引用。
struct StoredScreenshotInfo: Codable, Equatable, Sendable {
    /// 缩放压缩后的存档缩略图引用（供 `screenshotData(for:)` 读取）。
    let reference: String
    let storedPixelWidth: Int?
    let storedPixelHeight: Int?
    let originalPixelWidth: Int?
    let originalPixelHeight: Int?
    /// 原分辨率证据文件引用（未保留时为 nil）；同样可用 `screenshotData(for:)` 读取。
    let originalReference: String?
    let role: String?

    init(reference: String,
         storedPixelWidth: Int? = nil,
         storedPixelHeight: Int? = nil,
         originalPixelWidth: Int? = nil,
         originalPixelHeight: Int? = nil,
         originalReference: String? = nil,
         role: String? = nil) {
        self.reference = reference
        self.storedPixelWidth = storedPixelWidth
        self.storedPixelHeight = storedPixelHeight
        self.originalPixelWidth = originalPixelWidth
        self.originalPixelHeight = originalPixelHeight
        self.originalReference = originalReference
        self.role = role
    }

    /// 生成历史记录里的截图元数据（W3 在 `recordHistoryScreenshot` 中可直接 append）。
    func makeHistoryScreenshot(sequence: Int,
                               capturedAt: Date,
                               fallbackOriginalWidth: Int? = nil,
                               fallbackOriginalHeight: Int? = nil) -> TaskHistoryScreenshot {
        let originalW = originalPixelWidth ?? fallbackOriginalWidth ?? storedPixelWidth ?? 0
        let originalH = originalPixelHeight ?? fallbackOriginalHeight ?? storedPixelHeight ?? 0
        return TaskHistoryScreenshot(
            sequence: sequence,
            pixelWidth: originalW,
            pixelHeight: originalH,
            capturedAt: capturedAt,
            reference: reference,
            originalPixelWidth: originalW,
            originalPixelHeight: originalH,
            storedPixelWidth: storedPixelWidth,
            storedPixelHeight: storedPixelHeight,
            role: role,
            originalReference: originalReference
        )
    }
}

/// 历史截图保留策略。
///
/// 默认策略（可在 `FileTaskHistoryStore` 初始化时覆盖）：
/// - 决策帧（role != "verification"）：保留最近 6 张缩略图（≤900px）；
/// - 校验/反思帧（role == "verification"）：不受 6 张上限影响，独立保留最近 12 张缩略图；
/// - 原图证据：默认只为校验帧保存原分辨率 JPEG（72 帧中仅 5 帧校验图，约 0.5 MB/24 任务量级），
///   每任务最多保留 12 张原图；`keepOriginalForVerificationOnly == false` 时可对决策帧也保存原图；
/// - 淘汰、删除记录、清空、超出 `maxRecords` 时一并删除对应缩略图与原图文件。
struct TaskHistoryRetentionPolicy: Codable, Equatable, Sendable {
    /// 每任务保留的最近决策帧缩略图数量（默认 6）。
    var maxDecisionScreenshots: Int
    /// 每任务保留的最近校验帧缩略图数量（默认 12，独立于决策帧上限）。
    var maxVerificationScreenshots: Int
    /// 每任务保留的原分辨率证据数量上限（默认 12）。
    var maxOriginalsPerTask: Int
    /// 默认是否只为校验帧保留原图（默认 true）。
    var keepOriginalForVerificationOnly: Bool

    init(maxDecisionScreenshots: Int = TaskHistoryRecord.maxScreenshotsPerTask,
         maxVerificationScreenshots: Int = 12,
         maxOriginalsPerTask: Int = 12,
         keepOriginalForVerificationOnly: Bool = true) {
        self.maxDecisionScreenshots = max(0, maxDecisionScreenshots)
        self.maxVerificationScreenshots = max(0, maxVerificationScreenshots)
        self.maxOriginalsPerTask = max(0, maxOriginalsPerTask)
        self.keepOriginalForVerificationOnly = keepOriginalForVerificationOnly
    }

    static let `default` = TaskHistoryRetentionPolicy()

    /// 是否应按默认规则为某角色保存原图。
    func shouldPreserveOriginalByDefault(role: String?) -> Bool {
        let isVerification = role == TaskScreenshotRole.verification.rawValue
        if isVerification { return true }
        return !keepOriginalForVerificationOnly
    }
}

/// 纯逻辑裁剪结果：`kept` 为保留的截图（原顺序；超出原图上限的条目已清空 `originalReference`）；
/// `evicted` 为应删除缩略图/原图的条目；`droppedOriginalReferences` 为仅需删除原图、缩略图仍保留的文件引用。
struct TaskHistoryRetentionResult: Equatable, Sendable {
    var kept: [TaskHistoryScreenshot]
    var evicted: [TaskHistoryScreenshot]
    var droppedOriginalReferences: [String]
}

extension TaskHistoryRetentionPolicy {
    /// 根据角色分别保留最近 N 张，并限制原图数量。不触碰文件系统（由存储层执行删除）。
    func apply(to screenshots: [TaskHistoryScreenshot]) -> TaskHistoryRetentionResult {
        let verificationIndices = screenshots.indices.filter { screenshots[$0].isVerification }
        let decisionIndices = screenshots.indices.filter { !screenshots[$0].isVerification }
        let keptVerification = Set(verificationIndices.suffix(maxVerificationScreenshots))
        let keptDecision = Set(decisionIndices.suffix(maxDecisionScreenshots))
        let keptIndexSet = keptVerification.union(keptDecision)

        var kept: [TaskHistoryScreenshot] = []
        var evicted: [TaskHistoryScreenshot] = []
        for index in screenshots.indices {
            if keptIndexSet.contains(index) {
                kept.append(screenshots[index])
            } else {
                evicted.append(screenshots[index])
            }
        }

        // 原图数量上限：保留顺序靠后的（较新）原图，清空较早条目的 originalReference。
        var droppedOriginalReferences: [String] = []
        let originalIndices = kept.indices.filter { kept[$0].originalReference != nil }
        if originalIndices.count > maxOriginalsPerTask {
            let dropCount = originalIndices.count - maxOriginalsPerTask
            for index in originalIndices.prefix(dropCount) {
                if let ref = kept[index].originalReference {
                    droppedOriginalReferences.append(ref)
                    kept[index].originalReference = nil
                }
            }
        }
        return TaskHistoryRetentionResult(
            kept: kept,
            evicted: evicted,
            droppedOriginalReferences: droppedOriginalReferences
        )
    }

    /// 裁剪整条记录并返回应删除的文件引用（被淘汰截图的缩略图/原图 + 超过原图上限的旧原图）。
    func apply(to record: TaskHistoryRecord) -> (record: TaskHistoryRecord, referencesToDelete: [String]) {
        let result = apply(to: record.screenshots)
        var refsToDelete: [String] = []
        for shot in result.evicted {
            refsToDelete.append(shot.reference)
            if let original = shot.originalReference {
                refsToDelete.append(original)
            }
        }
        refsToDelete.append(contentsOf: result.droppedOriginalReferences)
        var updated = record
        updated.screenshots = result.kept
        return (updated, refsToDelete)
    }
}
