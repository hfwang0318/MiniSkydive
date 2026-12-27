import XCTest
import UIKit
@testable import MiniSkydiveIOS

/// 文件版任务历史存储：JSON 往返、排序、覆盖更新、上限清理、截图压缩存取、删除/清空与损坏兜底。
final class TaskHistoryStoreTests: XCTestCase {

    private var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MiniSkydiveHistoryTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        super.tearDown()
    }

    private func makeStore(maxRecords: Int = 40, maxScreenshotPixelSize: CGFloat = 900) -> FileTaskHistoryStore {
        FileTaskHistoryStore(
            rootDirectory: tempDirectory,
            maxRecords: maxRecords,
            maxScreenshotPixelSize: maxScreenshotPixelSize
        )
    }

    private func makeJPEG(width: Int, height: Int, color: UIColor = .systemTeal) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }.jpegData(compressionQuality: 0.85) ?? Data()
    }

    private func sampleRecord(goal: String, startedAt: TimeInterval, outcome: TaskOutcome = .completed(summary: "完成")) -> TaskHistoryRecord {
        let start = Date(timeIntervalSince1970: startedAt)
        return TaskHistoryRecord(
            goal: goal,
            startedAt: start,
            endedAt: start.addingTimeInterval(3.5),
            outcome: outcome,
            finalMessage: "完成",
            steps: [
                TaskHistoryStep(step: 0, kind: .user, text: goal, timestamp: start),
                TaskHistoryStep(step: 1, kind: .model, text: "click 10 20", timestamp: start.addingTimeInterval(1)),
                TaskHistoryStep(step: 1, kind: .result, text: "tap (5, 10)", timestamp: start.addingTimeInterval(2)),
            ],
            screenshots: []
        )
    }

    // MARK: - 记录往返与排序

    func testSaveLoadRoundTripOrderingAndPersistenceAcrossInstances() {
        let store = makeStore()
        let older = sampleRecord(goal: "旧任务", startedAt: 1_700_000_000)
        let newer = sampleRecord(goal: "新任务", startedAt: 1_700_000_100, outcome: .failed(message: "网络超时"))
        store.save(older)
        store.save(newer)

        let loaded = store.load()
        XCTAssertEqual(loaded.map(\.goal), ["新任务", "旧任务"], "最新任务排在最前")
        XCTAssertEqual(loaded.first?.steps.count, 3)
        XCTAssertEqual(loaded.first?.steps.map(\.kind), [.user, .model, .result])
        XCTAssertEqual(loaded.first?.steps[1].text, "click 10 20")
        XCTAssertEqual(loaded.first?.outcome, .failed(message: "网络超时"))
        XCTAssertEqual(loaded.last?.outcome, .completed(summary: "完成"))

        // 新实例从同一目录读取（模拟 App 重启）
        let reopened = makeStore()
        let again = reopened.load()
        XCTAssertEqual(again.map(\.id), [newer.id, older.id])
        XCTAssertEqual(again.first?.goal, "新任务")
        XCTAssertEqual(again.first?.finalMessage, "完成")
        XCTAssertEqual(again.first?.steps.map(\.text), newer.steps.map(\.text))
        XCTAssertEqual(again.first?.startedAt.timeIntervalSince1970 ?? 0, 1_700_000_100, accuracy: 0.0001)
        XCTAssertEqual(again.first?.duration ?? 0, 3.5, accuracy: 0.0001)
    }

    func testSaveUpsertsExistingRecordByID() {
        let store = makeStore()
        var record = sampleRecord(goal: "运行中", startedAt: 1_700_000_000, outcome: .running)
        record.endedAt = nil
        store.save(record)
        XCTAssertTrue(store.load()[0].isRunning)

        record.outcome = .completed(summary: "好了")
        record.endedAt = Date(timeIntervalSince1970: 1_700_000_005)
        record.finalMessage = "好了"
        record.steps.append(TaskHistoryStep(step: 2, kind: .info, text: "补记", timestamp: Date(timeIntervalSince1970: 1_700_000_004)))
        store.save(record)

        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1, "同一 id 应覆盖而不是追加")
        XCTAssertEqual(loaded[0].outcome, .completed(summary: "好了"))
        XCTAssertEqual(loaded[0].steps.count, 4)
    }

    func testMaxRecordsPrunesOldestRecordsAndTheirScreenshots() {
        let store = makeStore(maxRecords: 2)
        var first = sampleRecord(goal: "第一条", startedAt: 1_700_000_000)
        let ref = store.storeScreenshot(makeJPEG(width: 120, height: 240), taskID: first.id, sequence: 1)
        XCTAssertNotNil(ref)
        first.screenshots = [TaskHistoryScreenshot(sequence: 1, pixelWidth: 120, pixelHeight: 240, capturedAt: Date(), reference: ref!)]
        store.save(first)
        XCTAssertNotNil(store.screenshotData(for: ref!), "测试前提：截图已写入")

        let second = sampleRecord(goal: "第二条", startedAt: 1_700_000_100)
        let third = sampleRecord(goal: "第三条", startedAt: 1_700_000_200)
        store.save(second)
        store.save(third)

        let loaded = store.load()
        XCTAssertEqual(loaded.map(\.goal), ["第三条", "第二条"], "超出上限时清理最旧记录")
        XCTAssertNil(store.screenshotData(for: ref!), "被清理记录的截图文件也应删除")
    }

    // MARK: - 截图存取

    func testScreenshotStoreLoadDownscaleAndDelete() {
        let store = makeStore(maxScreenshotPixelSize: 400)
        let source = makeJPEG(width: 1200, height: 2400)
        let reference = store.storeScreenshot(source, taskID: UUID(), sequence: 7)
        XCTAssertNotNil(reference)
        XCTAssertFalse(reference!.isEmpty)

        guard let stored = store.screenshotData(for: reference!) else {
            return XCTFail("应能按引用读回截图")
        }
        XCTAssertFalse(stored.isEmpty)
        let image = UIImage(data: stored)
        XCTAssertNotNil(image, "读回的数据应可解码为图片")
        let maxSide = max(image?.size.width ?? 0, image?.size.height ?? 0)
        XCTAssertLessThanOrEqual(maxSide, 400.5, "大图应缩放到最长边不超过上限")
        XCTAssertGreaterThan(maxSide, 300, "缩放后仍保持清晰预览尺寸")

        store.deleteScreenshot(reference: reference!)
        XCTAssertNil(store.screenshotData(for: reference!), "删除引用后应读不到数据")
    }

    func testEmptyScreenshotDataIsRejected() {
        let store = makeStore()
        XCTAssertNil(store.storeScreenshot(Data(), taskID: UUID(), sequence: 1))
        XCTAssertNil(store.screenshotData(for: "screenshots/missing/none.jpg"))
    }

    func testPathTraversalReferenceIsRejected() {
        let store = makeStore()
        XCTAssertNil(store.screenshotData(for: "../../../../etc/passwd"))
        XCTAssertNil(store.screenshotData(for: "../history.json"))
    }

    // MARK: - 删除 / 清空 / 损坏兜底

    func testDeleteSingleRecordRemovesRecordAndScreenshots() {
        let store = makeStore()
        var record = sampleRecord(goal: "要删除", startedAt: 1_700_000_000)
        let taskID = record.id
        let ref = store.storeScreenshot(makeJPEG(width: 60, height: 120), taskID: taskID, sequence: 1)!
        record.screenshots = [TaskHistoryScreenshot(sequence: 1, pixelWidth: 60, pixelHeight: 120, capturedAt: Date(), reference: ref)]
        store.save(record)
        let keep = sampleRecord(goal: "保留", startedAt: 1_700_000_050)
        store.save(keep)
        XCTAssertNotNil(store.screenshotData(for: ref))

        store.delete(id: taskID)
        XCTAssertEqual(store.load().map(\.goal), ["保留"])
        XCTAssertNil(store.screenshotData(for: ref), "删除记录应同时清理其截图")
        XCTAssertEqual(makeStore().load().map(\.goal), ["保留"], "删除结果应落盘")
    }

    func testClearRemovesAllRecordsAndScreenshots() {
        let store = makeStore()
        var record = sampleRecord(goal: "清空", startedAt: 1_700_000_000)
        let ref = store.storeScreenshot(makeJPEG(width: 60, height: 120), taskID: record.id, sequence: 1)!
        record.screenshots = [TaskHistoryScreenshot(sequence: 1, pixelWidth: 60, pixelHeight: 120, capturedAt: Date(), reference: ref)]
        store.save(record)
        XCTAssertNotNil(store.screenshotData(for: ref))

        store.clear()
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertNil(store.screenshotData(for: ref))
        XCTAssertTrue(makeStore().load().isEmpty, "清空结果应落盘")
    }

    func testCorruptIndexFileFallsBackToEmptyHistory() {
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        try? Data("not-json{{".utf8).write(to: tempDirectory.appendingPathComponent("history.json"))
        let store = makeStore()
        XCTAssertTrue(store.load().isEmpty, "损坏的历史索引应回退为空，不影响启动")
    }
}
