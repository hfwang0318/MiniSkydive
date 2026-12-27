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

    // MARK: - 新存储接口：准确存档/原图尺寸、角色与原图证据

    func testStoreScreenshotInfoRecordsStoredAndOriginalDimensionsAndOriginalEvidence() {
        let store = makeStore(maxScreenshotPixelSize: 400)
        let taskID = UUID()
        let source = makeJPEG(width: 1200, height: 2400)
        let info = store.storeScreenshot(source, taskID: taskID, sequence: 7,
                                         role: TaskScreenshotRole.verification, preserveOriginal: nil)
        guard let info else { return XCTFail("应返回截图信息") }

        XCTAssertEqual(info.role, "verification")
        XCTAssertEqual(info.originalPixelWidth, 1200)
        XCTAssertEqual(info.originalPixelHeight, 2400)
        XCTAssertEqual(info.storedPixelWidth, 200, "1200x2400 缩到最长边 400 → 200x400")
        XCTAssertEqual(info.storedPixelHeight, 400)

        // 实际存档文件解码尺寸与元数据一致（≤900/400）
        guard let storedData = store.screenshotData(for: info.reference),
              let storedImage = UIImage(data: storedData) else {
            return XCTFail("应能读回缩略图")
        }
        let storedWidth = Int(storedImage.size.width * storedImage.scale)
        let storedHeight = Int(storedImage.size.height * storedImage.scale)
        XCTAssertEqual(storedWidth, info.storedPixelWidth)
        XCTAssertEqual(storedHeight, info.storedPixelHeight)
        XCTAssertLessThanOrEqual(max(storedWidth, storedHeight), 400)

        // 原图证据文件存在且保持原分辨率
        let originalReference = try? XCTUnwrap(info.originalReference)
        XCTAssertNotNil(originalReference)
        XCTAssertTrue(originalReference?.hasPrefix("originals/\(taskID.uuidString)/") ?? false)
        guard let originalData = info.originalReference.flatMap({ store.originalData(for: $0) }),
              let originalImage = UIImage(data: originalData) else {
            return XCTFail("应能读回原图证据")
        }
        XCTAssertEqual(Int(originalImage.size.width * originalImage.scale), 1200)
        XCTAssertEqual(Int(originalImage.size.height * originalImage.scale), 2400)

        // 元数据 helper 保持像素尺寸与角色准确
        let history = info.makeHistoryScreenshot(sequence: 7, capturedAt: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(history.pixelWidth, 1200)
        XCTAssertEqual(history.pixelHeight, 2400)
        XCTAssertEqual(history.originalPixelWidth, 1200)
        XCTAssertEqual(history.storedPixelWidth, 200)
        XCTAssertEqual(history.storedPixelHeight, 400)
        XCTAssertTrue(history.isVerification)
        XCTAssertEqual(history.originalReference, info.originalReference)
    }

    func testDecisionScreenshotDoesNotPreserveOriginalByDefaultAndLegacyCallStillWorks() {
        let store = makeStore(maxScreenshotPixelSize: 400)
        let taskID = UUID()
        let source = makeJPEG(width: 800, height: 1600)

        let decision = store.storeScreenshot(source, taskID: taskID, sequence: 1,
                                             role: TaskScreenshotRole.decision, preserveOriginal: nil)
        XCTAssertNotNil(decision?.reference)
        XCTAssertNil(decision?.originalReference, "默认策略决策帧不保存原图")
        XCTAssertEqual(decision?.originalPixelWidth, 800)
        XCTAssertEqual(decision?.storedPixelWidth, 200)
        XCTAssertEqual(decision?.storedPixelHeight, 400)
        XCTAssertNotNil(store.screenshotData(for: decision!.reference))

        let explicitOriginal = store.storeScreenshot(source, taskID: taskID, sequence: 2,
                                                     role: TaskScreenshotRole.decision, preserveOriginal: true)
        XCTAssertNotNil(explicitOriginal?.originalReference, "显式要求时决策帧也保存原图")

        // 旧接口调用兼容
        let legacyRef = store.storeScreenshot(makeJPEG(width: 120, height: 240), taskID: taskID, sequence: 3)
        XCTAssertNotNil(legacyRef)
        guard let legacyData = legacyRef.flatMap({ store.screenshotData(for: $0) }),
              let legacyImage = UIImage(data: legacyData) else {
            return XCTFail("旧接口截图应可读回")
        }
        XCTAssertEqual(Int(legacyImage.size.width), 120)
        XCTAssertEqual(Int(legacyImage.size.height), 240)
    }

    // MARK: - 保留策略

    func testRetentionKeepsLatestSixDecisionFramesAndPreservesVerificationFrames() {
        let store = makeStore()
        let taskID = UUID()
        var shots: [TaskHistoryScreenshot] = []
        let captured = Date(timeIntervalSince1970: 1_700_000_000)

        // 1 张较早的校验帧 + 8 张决策帧：校验帧不应因 6 张上限被淘汰
        let verify = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: taskID, sequence: 1,
                                            role: TaskScreenshotRole.verification, preserveOriginal: true)!
        shots.append(verify.makeHistoryScreenshot(sequence: 1, capturedAt: captured))
        for seq in 2...9 {
            let info = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: taskID, sequence: seq,
                                             role: TaskScreenshotRole.decision, preserveOriginal: nil)!
            shots.append(info.makeHistoryScreenshot(sequence: seq, capturedAt: captured.addingTimeInterval(Double(seq))))
        }
        let record = TaskHistoryRecord(goal: "保留策略", screenshots: shots)
        let trimmed = store.applyRetention(to: record)

        XCTAssertEqual(trimmed.screenshots.map(\.sequence), [1, 4, 5, 6, 7, 8, 9],
                       "校验帧保留；决策帧只保留最近 6 张（4…9）")
        XCTAssertTrue(trimmed.screenshots.first?.isVerification ?? false)
        XCTAssertEqual(trimmed.screenshots.filter { !$0.isVerification }.count, 6)

        // 淘汰的决策帧文件应被删除，保留文件仍在
        for evicted in shots where [2, 3].contains(evicted.sequence) {
            XCTAssertNil(store.screenshotData(for: evicted.reference), "淘汰的 seq \(evicted.sequence) 文件应删除")
        }
        XCTAssertNotNil(store.screenshotData(for: verify.reference), "校验帧文件应保留")
        XCTAssertNotNil(store.originalData(for: verify.originalReference ?? ""), "校验帧原图证据应保留")
        XCTAssertNotNil(store.screenshotData(for: trimmed.screenshots.last!.reference))
    }

    func testRetentionEvictsOldestVerificationFramesAndCleansOriginals() {
        let policy = TaskHistoryRetentionPolicy(maxDecisionScreenshots: 6,
                                                maxVerificationScreenshots: 2,
                                                maxOriginalsPerTask: 5)
        let store = FileTaskHistoryStore(rootDirectory: tempDirectory,
                                         maxRecords: 40,
                                         maxScreenshotPixelSize: 900,
                                         retentionPolicy: policy)
        let taskID = UUID()
        var shots: [TaskHistoryScreenshot] = []
        for seq in 1...4 {
            let info = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: taskID, sequence: seq,
                                             role: TaskScreenshotRole.verification, preserveOriginal: true)!
            shots.append(info.makeHistoryScreenshot(sequence: seq, capturedAt: Date(timeIntervalSince1970: TimeInterval(seq))))
        }
        let record = TaskHistoryRecord(goal: "校验帧上限", screenshots: shots)
        let trimmed = store.applyRetention(to: record)
        XCTAssertEqual(trimmed.screenshots.map(\.sequence), [3, 4], "校验帧超过上限时淘汰最早的")
        for evicted in shots where [1, 2].contains(evicted.sequence) {
            XCTAssertNil(store.screenshotData(for: evicted.reference), "淘汰校验帧缩略图应删除")
            XCTAssertNil(store.originalData(for: evicted.originalReference ?? ""), "淘汰校验帧原图应删除")
        }
        for kept in shots where [3, 4].contains(kept.sequence) {
            XCTAssertNotNil(store.screenshotData(for: kept.reference))
            XCTAssertNotNil(store.originalData(for: kept.originalReference ?? ""))
        }
    }

    func testRetentionCapsOriginalsPerTaskAndClearsDroppedReferences() {
        let policy = TaskHistoryRetentionPolicy(maxDecisionScreenshots: 6,
                                                maxVerificationScreenshots: 12,
                                                maxOriginalsPerTask: 1)
        let store = FileTaskHistoryStore(rootDirectory: tempDirectory,
                                         maxRecords: 40,
                                         maxScreenshotPixelSize: 900,
                                         retentionPolicy: policy)
        let taskID = UUID()
        var shots: [TaskHistoryScreenshot] = []
        for seq in 1...2 {
            let info = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: taskID, sequence: seq,
                                             role: TaskScreenshotRole.verification, preserveOriginal: true)!
            shots.append(info.makeHistoryScreenshot(sequence: seq, capturedAt: Date(timeIntervalSince1970: TimeInterval(seq))))
        }
        let record = TaskHistoryRecord(goal: "原图上限", screenshots: shots)
        let trimmed = store.applyRetention(to: record)
        XCTAssertEqual(trimmed.screenshots.map(\.sequence), [1, 2])
        // maxOriginalsPerTask 在写入时已删除最旧原图；裁剪结果也清空超出上限条目的引用
        XCTAssertNil(trimmed.screenshots[0].originalReference, "较早条目的原图引用应被清空")
        XCTAssertNotNil(trimmed.screenshots[1].originalReference)
        XCTAssertNil(store.originalData(for: shots[0].originalReference ?? ""))
        XCTAssertNotNil(store.originalData(for: shots[1].originalReference ?? ""))
        XCTAssertNotNil(store.screenshotData(for: shots[0].reference), "仅裁掉原图时缩略图仍保留")
    }

    func testRunningOriginalsLimitDeletesOldestOnStore() {
        let policy = TaskHistoryRetentionPolicy(maxOriginalsPerTask: 2)
        let store = FileTaskHistoryStore(rootDirectory: tempDirectory,
                                         maxRecords: 40,
                                         maxScreenshotPixelSize: 900,
                                         retentionPolicy: policy)
        let taskID = UUID()
        var infos: [StoredScreenshotInfo] = []
        for seq in 1...4 {
            let info = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: taskID, sequence: seq,
                                             role: TaskScreenshotRole.verification, preserveOriginal: true)!
            infos.append(info)
        }
        // 读取最后一次写入触发 ioQueue 同步，确保异步写入/删除完成
        XCTAssertNotNil(store.screenshotData(for: infos[3].reference))
        XCTAssertNil(store.originalData(for: infos[0].originalReference ?? ""), "超过每任务原图上限的最旧原图应删除")
        XCTAssertNil(store.originalData(for: infos[1].originalReference ?? ""))
        XCTAssertNotNil(store.originalData(for: infos[2].originalReference ?? ""))
        XCTAssertNotNil(store.originalData(for: infos[3].originalReference ?? ""))
        XCTAssertNotNil(store.screenshotData(for: infos[0].reference), "缩略图不受原图上限影响")
    }

    func testDeleteClearAndMaxRecordsCleanupOriginalsDirectory() {
        let store = makeStore(maxRecords: 1)
        var recordA = sampleRecord(goal: "A", startedAt: 1_700_000_000)
        let infoA = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: recordA.id, sequence: 1,
                                          role: TaskScreenshotRole.verification, preserveOriginal: true)!
        recordA.screenshots = [infoA.makeHistoryScreenshot(sequence: 1, capturedAt: Date())]
        store.save(recordA)
        XCTAssertNotNil(store.originalData(for: infoA.originalReference ?? ""))

        // 超出 maxRecords：最旧记录的原图一并清理
        var recordB = sampleRecord(goal: "B", startedAt: 1_700_000_100)
        let infoB = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: recordB.id, sequence: 1,
                                          role: TaskScreenshotRole.verification, preserveOriginal: true)!
        recordB.screenshots = [infoB.makeHistoryScreenshot(sequence: 1, capturedAt: Date())]
        store.save(recordB)
        XCTAssertEqual(store.load().map(\.goal), ["B"])
        XCTAssertNil(store.screenshotData(for: infoA.reference))
        XCTAssertNil(store.originalData(for: infoA.originalReference ?? ""), "超 maxRecords 淘汰记录的原图应清理")
        XCTAssertNotNil(store.originalData(for: infoB.originalReference ?? ""))

        // 删除单条记录清理原图
        store.delete(id: recordB.id)
        XCTAssertNil(store.screenshotData(for: infoB.reference))
        XCTAssertNil(store.originalData(for: infoB.originalReference ?? ""), "删除记录应清理原图")

        // 清空清理所有
        var recordC = sampleRecord(goal: "C", startedAt: 1_700_000_200)
        let infoC = store.storeScreenshot(makeJPEG(width: 100, height: 200), taskID: recordC.id, sequence: 1,
                                          role: TaskScreenshotRole.verification, preserveOriginal: true)!
        recordC.screenshots = [infoC.makeHistoryScreenshot(sequence: 1, capturedAt: Date())]
        store.save(recordC)
        XCTAssertNotNil(store.originalData(for: infoC.originalReference ?? ""))
        store.clear()
        XCTAssertNil(store.screenshotData(for: infoC.reference))
        XCTAssertNil(store.originalData(for: infoC.originalReference ?? ""), "清空历史应清理原图")
    }
}
