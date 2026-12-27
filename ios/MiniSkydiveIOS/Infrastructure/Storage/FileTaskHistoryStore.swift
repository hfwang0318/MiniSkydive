import Foundation
import UIKit

/// 基于 Application Support 目录的任务历史持久化。
///
/// - `<root>/history.json`：全部任务记录（JSON 数组，按开始时间倒序，最多保留 `maxRecords` 条）；
/// - `<root>/screenshots/<taskID>/<sequence>-<随机>.jpg`：每张截图的缩放压缩副本
///   （每任务最多保留 `TaskHistoryRecord.maxScreenshotsPerTask` 张，由上层决定淘汰）。
///
/// 记录 JSON 同步原子写入（体积小），截图压缩与文件写入在串行后台队列执行，不阻塞主线程；
/// `screenshotData(for:)` 会等待队列中已排队的写入完成后再读取。
final class FileTaskHistoryStore: TaskHistoryStoring, @unchecked Sendable {

    private let rootDirectory: URL
    private let screenshotsDirectory: URL
    private let indexURL: URL
    private let maxRecords: Int
    private let maxScreenshotPixelSize: CGFloat

    private let lock = NSLock()
    private var records: [TaskHistoryRecord]

    private let ioQueue = DispatchQueue(label: "ai.miniskydive.ios.task-history.io", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(rootDirectory: URL? = nil,
         maxRecords: Int = 40,
         maxScreenshotPixelSize: CGFloat = 900) {
        let root = rootDirectory ?? Self.defaultRootDirectory()
        self.rootDirectory = root
        self.screenshotsDirectory = root.appendingPathComponent("screenshots", isDirectory: true)
        self.indexURL = root.appendingPathComponent("history.json", isDirectory: false)
        self.maxRecords = max(1, maxRecords)
        self.maxScreenshotPixelSize = maxScreenshotPixelSize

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
        self.records = Self.readRecords(from: self.indexURL, decoder: decoder)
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
        let snapshot = records
        lock.unlock()
        deleteScreenshotDirectory(taskID: id)
        writeRecords(snapshot)
    }

    func clear() {
        lock.lock()
        records.removeAll()
        lock.unlock()
        ioQueue.async { [screenshotsDirectory] in
            let fm = FileManager.default
            try? fm.removeItem(at: screenshotsDirectory)
            try? fm.createDirectory(at: screenshotsDirectory, withIntermediateDirectories: true)
        }
        writeRecords([])
    }

    @discardableResult
    func storeScreenshot(_ data: Data, taskID: UUID, sequence: Int) -> String? {
        guard !data.isEmpty else { return nil }
        let token = UUID().uuidString.prefix(8).lowercased()
        let reference = "screenshots/\(taskID.uuidString)/\(sequence)-\(token).jpg"
        let destination = rootDirectory.appendingPathComponent(reference, isDirectory: false)
        let directory = destination.deletingLastPathComponent()
        let maxPixel = maxScreenshotPixelSize
        let prepared = Self.prepareScreenshotData(data, maxPixel: maxPixel)
        guard !prepared.isEmpty else { return nil }
        ioQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? prepared.write(to: destination, options: .atomic)
        }
        return reference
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
    }

    // MARK: - 内部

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
        let directory = screenshotsDirectory.appendingPathComponent(taskID.uuidString, isDirectory: true)
        ioQueue.async {
            try? FileManager.default.removeItem(at: directory)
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

    /// 把截图缩放（最长边不超过 `maxPixel`）并重新压缩为 JPEG，控制历史存储体积。
    private static func prepareScreenshotData(_ data: Data, maxPixel: CGFloat) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > maxPixel, maxSide > 0 else {
            return image.jpegData(compressionQuality: 0.8) ?? data
        }
        let scale = maxPixel / maxSide
        let target = CGSize(
            width: max(1, (image.size.width * scale).rounded()),
            height: max(1, (image.size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.78) ?? data
    }
}
