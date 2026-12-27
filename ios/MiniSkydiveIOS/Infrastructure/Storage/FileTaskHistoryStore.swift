import Foundation
import UIKit

/// 基于 Application Support 目录的任务历史持久化。
///
/// - `<root>/history.json`：全部任务记录（JSON 数组，按开始时间倒序，最多保留 `maxRecords` 条）；
/// - `<root>/screenshots/<taskID>/<sequence>-<随机>.jpg`：每张截图的缩放压缩副本（最长边 ≤ `maxScreenshotPixelSize`）；
/// - `<root>/originals/<taskID>/<sequence>-<随机>.jpg`：原分辨率证据文件（默认仅慢校验/反思帧保留，受 `maxOriginalsPerTask` 限制）。
///
/// 记录 JSON 同步原子写入（体积小），截图压缩与文件写入在串行后台队列执行，不阻塞主线程；
/// `screenshotData(for:)` 会等待队列中已排队的写入完成后再读取。
///
/// 保留策略（`TaskHistoryRetentionPolicy`）：决策帧保留最近 6 张，校验帧独立保留最近 12 张且不受 6 张上限淘汰；
/// 由调用方在写入截图后调用 `applyRetention(to:)` 裁剪并删除被淘汰文件；删除记录 / 清空 / 超出 `maxRecords` 时
/// 会一并清理 `screenshots/` 与 `originals/` 下对应任务目录。
final class FileTaskHistoryStore: TaskHistoryStoring, @unchecked Sendable {

    private let rootDirectory: URL
    private let screenshotsDirectory: URL
    private let originalsDirectory: URL
    private let indexURL: URL
    private let maxRecords: Int
    private let maxScreenshotPixelSize: CGFloat
    private let retentionPolicy: TaskHistoryRetentionPolicy

    private let lock = NSLock()
    private var records: [TaskHistoryRecord]
    /// 每任务已写入的原图引用（FIFO），用于限制 `maxOriginalsPerTask`。
    private var originalsByTask: [UUID: [String]] = [:]

    private let ioQueue = DispatchQueue(label: "ai.miniskydive.ios.task-history.io", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(rootDirectory: URL? = nil,
         maxRecords: Int = 40,
         maxScreenshotPixelSize: CGFloat = 900,
         retentionPolicy: TaskHistoryRetentionPolicy = .default) {
        let root = rootDirectory ?? Self.defaultRootDirectory()
        self.rootDirectory = root
        self.screenshotsDirectory = root.appendingPathComponent("screenshots", isDirectory: true)
        self.originalsDirectory = root.appendingPathComponent("originals", isDirectory: true)
        self.indexURL = root.appendingPathComponent("history.json", isDirectory: false)
        self.maxRecords = max(1, maxRecords)
        self.maxScreenshotPixelSize = maxScreenshotPixelSize
        self.retentionPolicy = retentionPolicy

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        self.decoder = decoder

        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.screenshotsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.originalsDirectory, withIntermediateDirectories: true)
        let loaded = Self.readRecords(from: self.indexURL, decoder: decoder)
        self.records = loaded
        for record in loaded {
            let originals = record.screenshots.compactMap(\.originalReference)
            if !originals.isEmpty {
                originalsByTask[record.id] = originals
            }
        }
    }

    /// 默认存储位置：`Library/Application Support/MiniSkydive/TaskHistory`。
    static func defaultRootDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("MiniSkydive", isDirectory: true)
            .appendingPathComponent("TaskHistory", isDirectory: true)
    }

    /// 当前生效的保留策略（只读）。
    var policy: TaskHistoryRetentionPolicy { retentionPolicy }

    // MARK: - TaskHistoryStoring

    func load() -> [TaskHistoryRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    func save(_ record: TaskHistoryRecord) {
        lock.lock()
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        records.sort { $0.startedAt > $1.startedAt }
        var removed: [TaskHistoryRecord] = []
        if records.count > maxRecords {
            removed = Array(records[maxRecords...])
            records.removeSubrange(maxRecords...)
        }
        let snapshot = records
        lock.unlock()

        for item in removed {
            deleteScreenshotDirectory(taskID: item.id)
        }
        writeRecords(snapshot)
    }

    func delete(id: UUID) {
        lock.lock()
        records.removeAll { $0.id == id }
        originalsByTask.removeValue(forKey: id)
        let snapshot = records
        lock.unlock()
        deleteScreenshotDirectory(taskID: id)
        writeRecords(snapshot)
    }

    func clear() {
        lock.lock()
        records.removeAll()
        originalsByTask.removeAll()
        lock.unlock()
        ioQueue.async { [screenshotsDirectory, originalsDirectory] in
            let fm = FileManager.default
            try? fm.removeItem(at: screenshotsDirectory)
            try? fm.removeItem(at: originalsDirectory)
            try? fm.createDirectory(at: screenshotsDirectory, withIntermediateDirectories: true)
            try? fm.createDirectory(at: originalsDirectory, withIntermediateDirectories: true)
        }
        writeRecords([])
    }

    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int) -> String? {
        storeScreenshotWithInfo(data, taskID: taskID, sequence: sequence, role: TaskScreenshotRole.decision.rawValue, preserveOriginal: false)?.reference
    }

    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int, role: String, preserveOriginal: Bool?) -> StoredScreenshotInfo? {
        storeScreenshotWithInfo(data, taskID: taskID, sequence: sequence, role: role, preserveOriginal: preserveOriginal)
    }

    private func storeScreenshotWithInfo(_ data: Data,
                                         taskID: UUID,
                                         sequence: Int,
                                         role: String,
                                         preserveOriginal: Bool?) -> StoredScreenshotInfo? {
        guard !data.isEmpty else { return nil }
        let prepared = Self.prepareScreenshot(data, maxPixel: maxScreenshotPixelSize)
        guard !prepared.thumbnailData.isEmpty else { return nil }
        let token = UUID().uuidString.prefix(8).lowercased()
        let reference = "screenshots/\(taskID.uuidString)/\(sequence)-\(token).jpg"
        writeFile(prepared.thumbnailData, relativePath: reference, createDirectory: screenshotsDirectory.appendingPathComponent(taskID.uuidString, isDirectory: true))

        let normalizedRole = role.isEmpty ? TaskScreenshotRole.decision.rawValue : role
        let shouldPreserve = preserveOriginal ?? retentionPolicy.shouldPreserveOriginalByDefault(role: normalizedRole)
        var originalReference: String?
        if shouldPreserve, retentionPolicy.maxOriginalsPerTask > 0 {
            let original = "originals/\(taskID.uuidString)/\(sequence)-\(token).jpg"
            writeFile(prepared.originalData, relativePath: original, createDirectory: originalsDirectory.appendingPathComponent(taskID.uuidString, isDirectory: true))
            originalReference = original
            let overflow = registerOriginal(original, taskID: taskID)
            for ref in overflow {
                deleteScreenshot(reference: ref)
            }
        }
        return StoredScreenshotInfo(
            reference: reference,
            storedPixelWidth: prepared.storedWidth,
            storedPixelHeight: prepared.storedHeight,
            originalPixelWidth: prepared.originalWidth,
            originalPixelHeight: prepared.originalHeight,
            originalReference: originalReference,
            role: normalizedRole
        )
    }

    func screenshotData(for reference: String) -> Data? {
        let url = resolvedURL(for: reference)
        return ioQueue.sync {
            try? Data(contentsOf: url)
        }
    }

    func deleteScreenshot(reference: String) {
        let url = resolvedURL(for: reference)
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
        lock.lock()
        for (taskID, list) in originalsByTask where list.contains(reference) {
            originalsByTask[taskID] = list.filter { $0 != reference }
        }
        lock.unlock()
    }

    func applyRetention(to record: TaskHistoryRecord) -> TaskHistoryRecord {
        let outcome = retentionPolicy.apply(to: record)
        guard !outcome.referencesToDelete.isEmpty || outcome.record.screenshots != record.screenshots else {
            return record
        }
        for ref in outcome.referencesToDelete {
            deleteScreenshot(reference: ref)
        }
        return outcome.record
    }

    // MARK: - 内部

    private func registerOriginal(_ reference: String, taskID: UUID) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var list = originalsByTask[taskID] ?? []
        list.append(reference)
        var overflow: [String] = []
        if list.count > retentionPolicy.maxOriginalsPerTask {
            let removeCount = list.count - retentionPolicy.maxOriginalsPerTask
            overflow = Array(list.prefix(removeCount))
            list.removeFirst(removeCount)
        }
        originalsByTask[taskID] = list.isEmpty ? nil : list
        return overflow
    }

    private func writeFile(_ data: Data, relativePath: String, createDirectory directory: URL) {
        let destination = rootDirectory.appendingPathComponent(relativePath, isDirectory: false)
        ioQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: destination, options: .atomic)
        }
    }

    /// 把相对引用解析到历史根目录下，拒绝越界路径（`..` 等）。
    private func resolvedURL(for reference: String) -> URL {
        let rootPath = rootDirectory.standardizedFileURL.path
        let candidate = rootDirectory.appendingPathComponent(reference, isDirectory: false).standardizedFileURL
        guard candidate.path.hasPrefix(rootPath + "/") else {
            return rootDirectory.appendingPathComponent("__invalid__", isDirectory: false)
        }
        return candidate
    }

    private func deleteScreenshotDirectory(taskID: UUID) {
        lock.lock()
        originalsByTask.removeValue(forKey: taskID)
        lock.unlock()
        let screenshots = screenshotsDirectory.appendingPathComponent(taskID.uuidString, isDirectory: true)
        let originals = originalsDirectory.appendingPathComponent(taskID.uuidString, isDirectory: true)
        ioQueue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: screenshots)
            try? fm.removeItem(at: originals)
        }
    }

    private func writeRecords(_ snapshot: [TaskHistoryRecord]) {
        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            // 历史持久化失败不应影响主流程（与 Live Activity/Keychain 失败处理一致，静默忽略）。
        }
    }

    private static func readRecords(from url: URL, decoder: JSONDecoder) -> [TaskHistoryRecord] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode([TaskHistoryRecord].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.startedAt > $1.startedAt }
    }

    private struct PreparedScreenshot {
        let thumbnailData: Data
        let originalData: Data
        let storedWidth: Int?
        let storedHeight: Int?
        let originalWidth: Int?
        let originalHeight: Int?
    }

    private static func pixelSize(of image: UIImage) -> (width: Int, height: Int) {
        if let cg = image.cgImage {
            return (cg.width, cg.height)
        }
        return (
            Int((image.size.width * image.scale).rounded()),
            Int((image.size.height * image.scale).rounded())
        )
    }

    /// 把截图缩放（最长边不超过 `maxPixel`）并重新压缩为 JPEG，同时记录原图尺寸与实际存档尺寸。
    private static func prepareScreenshot(_ data: Data, maxPixel: CGFloat) -> PreparedScreenshot {
        guard let image = UIImage(data: data) else {
            return PreparedScreenshot(
                thumbnailData: data,
                originalData: data,
                storedWidth: nil,
                storedHeight: nil,
                originalWidth: nil,
                originalHeight: nil
            )
        }
        let original = pixelSize(of: image)
        let maxSide = CGFloat(max(original.width, original.height))
        if maxSide <= maxPixel || maxSide <= 0 || maxPixel <= 0 {
            let recompressed = image.jpegData(compressionQuality: 0.8) ?? data
            return PreparedScreenshot(
                thumbnailData: recompressed,
                originalData: data,
                storedWidth: original.width,
                storedHeight: original.height,
                originalWidth: original.width,
                originalHeight: original.height
            )
        }
        let scale = maxPixel / maxSide
        let target = CGSize(
            width: max(1, (CGFloat(original.width) * scale).rounded()),
            height: max(1, (CGFloat(original.height) * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        let thumbnail = rendered.jpegData(compressionQuality: 0.78) ?? data
        let decodedSize = UIImage(data: thumbnail).map { pixelSize(of: $0) }
            ?? (width: Int(target.width), height: Int(target.height))
        return PreparedScreenshot(
            thumbnailData: thumbnail,
            originalData: data,
            storedWidth: decodedSize.width,
            storedHeight: decodedSize.height,
            originalWidth: original.width,
            originalHeight: original.height
        )
    }
}
