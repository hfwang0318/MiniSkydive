import Foundation

/// 任务历史本地持久化抽象。
///
/// 生产实现 `FileTaskHistoryStore` 写入 Application Support 目录（历史索引 JSON + 截图文件）；
/// 单元测试注入内存实现，不触碰真实磁盘。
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
}
