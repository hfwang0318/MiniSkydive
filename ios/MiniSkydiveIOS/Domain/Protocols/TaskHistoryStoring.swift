import Foundation

/// 任务历史本地持久化抽象。
///
/// 生产实现 `FileTaskHistoryStore` 写入 Application Support 目录（历史索引 JSON + 截图文件）；
/// 单元测试注入内存实现，不触碰真实磁盘。
///
/// 兼容性：新增的 `storeScreenshot(_:taskID:sequence:role:preserveOriginal:)` 与
/// `applyRetention(to:)` 均提供协议扩展默认实现，已有的内存/测试 conformer 无需修改即可编译。
protocol TaskHistoryStoring: AnyObject {
    /// 读取全部历史记录（按开始时间倒序，最新在前）。
    func load() -> [TaskHistoryRecord]
    /// 新增或更新一条记录（按 `id` 覆盖）；超出保留上限时自动清理最旧记录。
    func save(_ record: TaskHistoryRecord)
    /// 删除单条记录及其截图文件。
    func delete(id: UUID)
    /// 清空全部历史记录及截图文件。
    func clear()
    /// 写入一张截图（可压缩/缩放），返回可用于 `screenshotData(for:)` 的引用；失败返回 nil。
    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int) -> String?
    /// 按引用读取截图数据；引用不存在或损坏时返回 nil。
    func screenshotData(for reference: String) -> Data?
    /// 删除单张截图文件（超出每任务保留数量时调用）。
    func deleteScreenshot(reference: String)

    /// 写入一张截图并返回完整元数据（实际存档尺寸、原图尺寸、原图证据引用、角色）。
    /// `preserveOriginal == nil` 时按保留策略决定（默认校验帧保存原图、决策帧不保存）。
    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int, role: String, preserveOriginal: Bool?) -> StoredScreenshotInfo?

    /// 按存储的保留策略裁剪记录中的截图列表，删除被淘汰的缩略图/原图文件并返回裁剪后的记录。
    /// 调用方需把返回的记录写回并 `save`（默认实现不改动记录）。
    func applyRetention(to record: TaskHistoryRecord) -> TaskHistoryRecord
}

extension TaskHistoryStoring {
    /// 默认实现：包装旧 3 参接口，只返回引用与角色（无尺寸/原图信息）。
    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int, role: String, preserveOriginal: Bool?) -> StoredScreenshotInfo? {
        guard let reference = storeScreenshot(data, taskID: taskID, sequence: sequence) else { return nil }
        return StoredScreenshotInfo(reference: reference, role: role)
    }

    /// 便捷重载：使用枚举角色。`preserveOriginal == nil` 时按策略决定。
    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int, role: TaskScreenshotRole, preserveOriginal: Bool? = nil) -> StoredScreenshotInfo? {
        storeScreenshot(data, taskID: taskID, sequence: sequence, role: role.rawValue, preserveOriginal: preserveOriginal)
    }

    /// 默认实现使用 `TaskHistoryRetentionPolicy.default` 做纯逻辑裁剪，并通过 `deleteScreenshot` 删除被淘汰文件
    /// （内存测试实现等无需自行实现即可获得相同的 6 决策 + 12 校验保留策略）。
    func applyRetention(to record: TaskHistoryRecord) -> TaskHistoryRecord {
        let outcome = TaskHistoryRetentionPolicy.default.apply(to: record)
        for reference in outcome.referencesToDelete {
            deleteScreenshot(reference: reference)
        }
        return outcome.record
    }

    /// 读取原分辨率证据文件（与 `screenshotData(for:)` 等价，路径校验一致）。
    func originalData(for reference: String) -> Data? {
        screenshotData(for: reference)
    }
}
