import UIKit
import XCTest
@testable import MiniSkydiveIOS

/// E 项：慢校验帧落盘（role=verification + 原图保留 + verifyScreenshotRef/Seq）、
/// 普通截图真实尺寸、跨任务记忆边界与旧结算页支付防护。
@MainActor
final class AppModelVerificationMemoryTests: XCTestCase {

    private func settings(maxSteps: Int = 12) -> AppSettings {
        var s = appTestSettings(keepAliveEnabled: false)
        s.llm.maxSteps = maxSteps
        return s
    }

    func testVerificationScreenshotPersistedWithRoleOriginalAndReflectReference() async {
        let llm = FakeLlm(
            fastResponses: ["click 200 400\ndone \"完成\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let harness = AppTestHarness(settings: settings(), llm: llm)
        harness.executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 60)
        let model = harness.model

        model.taskInput = "点击并检查"
        model.startTask()
        let finished = await waitUntil(timeout: 6) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(finished, "实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")

        guard let record = model.taskHistory.first else { return XCTFail("应有历史记录") }
        XCTAssertEqual(record.screenshots.count, 2, "应有 1 张决策帧 + 1 张慢校验帧")
        let decision = record.screenshots.first { !$0.isVerification }
        let verification = record.screenshots.first(where: \.isVerification)
        XCTAssertNotNil(decision)
        XCTAssertNotNil(verification)

        // 普通决策帧：通过新 store API 记录准确尺寸；默认不保留原图
        if let decision {
            XCTAssertEqual(decision.sequence, 1)
            XCTAssertEqual(decision.role, TaskScreenshotRole.decision.rawValue)
            XCTAssertNil(decision.originalReference, "默认决策帧不保存原图")
            XCTAssertEqual(decision.storedPixelWidth, 36)
            XCTAssertEqual(decision.storedPixelHeight, 72)
            XCTAssertEqual(decision.resolvedOriginalPixelWidth, 36)
            XCTAssertEqual(decision.resolvedOriginalPixelHeight, 72)
            XCTAssertNotNil(harness.historyStore.screenshotData(for: decision.reference))
        }

        // 验证帧：role=verification，记录原图引用且原图实际落盘
        if let verification {
            XCTAssertEqual(verification.sequence, 2, "验证帧使用自己的截图序号，不替换决策帧")
            XCTAssertEqual(verification.role, TaskScreenshotRole.verification.rawValue)
            XCTAssertEqual(verification.storedPixelWidth, 36)
            XCTAssertEqual(verification.storedPixelHeight, 72)
            XCTAssertEqual(verification.resolvedOriginalPixelWidth, 36)
            XCTAssertEqual(verification.resolvedOriginalPixelHeight, 72)
            let originalRef = verification.originalReference
            XCTAssertNotNil(originalRef, "校验帧应默认保留原图证据")
            if let originalRef {
                XCTAssertTrue(harness.historyStore.storedOriginalReferences.contains(originalRef))
                XCTAssertNotNil(harness.historyStore.originalData(for: originalRef), "原图应可从存储读取")
            }
            XCTAssertNotNil(harness.historyStore.screenshotData(for: verification.reference))
        }
        XCTAssertEqual(model.latestScreenshot?.sequence, 1, "验证帧不应替换界面上的决策帧预览")

        // 反思轮/审计引用校验帧 ref 与 seq
        let reflectTurn = (record.turns ?? []).first { $0.callMode == LlmCallMode.slowReflect.rawValue }
        XCTAssertEqual(reflectTurn?.verifyScreenshotRef, verification?.reference)
        XCTAssertEqual(reflectTurn?.screenshotSequence, verification?.sequence)
        let reflectEvent = (record.auditEvents ?? []).first { $0.type == TaskAuditEventType.reflect }
        XCTAssertEqual(reflectEvent?.payload?["verifyScreenshotRef"]?.stringValue, verification?.reference)
        XCTAssertEqual(reflectEvent?.payload?["verifyScreenshotSeq"]?.intValue, verification?.sequence)
    }

    func testFileHistoryStoreRecordsStoredAndOriginalDimensionsAndPersistsVerificationOriginal() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("w3-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let fileStore = FileTaskHistoryStore(rootDirectory: tempRoot)

        let llm = FakeLlm(
            fastResponses: ["click 400 800\ndone \"完成\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let harness = AppTestHarness(
            settings: settings(),
            llm: llm,
            screenshotSource: FakeScreenshotSource(pixelWidth: 1200, pixelHeight: 600),
            customHistoryStore: fileStore
        )
        harness.executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 60)
        let model = harness.model

        model.taskInput = "高分屏点击"
        model.startTask()
        let finished = await waitUntil(timeout: 6) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(finished, "实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")

        guard let record = fileStore.load().first else { return XCTFail("文件存储应有历史记录") }
        let decision = record.screenshots.first { !$0.isVerification }
        let verification = record.screenshots.first(where: \.isVerification)
        XCTAssertEqual(decision?.storedPixelWidth, 900, "存档副本最长边应缩到 900")
        XCTAssertEqual(decision?.storedPixelHeight, 450)
        XCTAssertEqual(decision?.resolvedOriginalPixelWidth, 1200, "原图尺寸应记录为 1200x600")
        XCTAssertEqual(decision?.resolvedOriginalPixelHeight, 600)
        XCTAssertNil(decision?.originalReference)
        XCTAssertEqual(verification?.storedPixelWidth, 900)
        XCTAssertEqual(verification?.storedPixelHeight, 450)
        XCTAssertEqual(verification?.resolvedOriginalPixelWidth, 1200)
        XCTAssertEqual(verification?.resolvedOriginalPixelHeight, 600)
        let originalRef = try XCTUnwrap(verification?.originalReference, "校验帧原图引用应写入历史")
        let originalData = try XCTUnwrap(fileStore.originalData(for: originalRef), "校验帧原图文件应保留")
        let originalImage = try XCTUnwrap(UIImage(data: originalData))
        XCTAssertEqual(originalImage.cgImage?.width, 1200)
        XCTAssertEqual(originalImage.cgImage?.height, 600)
        let storedData = try XCTUnwrap(decision.flatMap { fileStore.screenshotData(for: $0.reference) })
        let storedImage = try XCTUnwrap(UIImage(data: storedData))
        XCTAssertEqual(storedImage.cgImage?.width, 900)
        XCTAssertEqual(storedImage.cgImage?.height, 450)

        // 落盘 JSON 不包含 API key
        let jsonURL = tempRoot.appendingPathComponent("history.json")
        let jsonText = try String(contentsOf: jsonURL, encoding: .utf8)
        XCTAssertFalse(jsonText.contains("test-key"))
        XCTAssertFalse(jsonText.contains("apiKey"))

        // 旧 JSON 兼容：移除新增字段后仍可被 FileTaskHistoryStore 读取
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [[String: Any]])
        XCTAssertFalse(raw.isEmpty)
        raw[0].removeValue(forKey: "turns")
        raw[0].removeValue(forKey: "auditEvents")
        raw[0].removeValue(forKey: "configSnapshot")
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        try legacyData.write(to: jsonURL, options: .atomic)
        let reloaded = FileTaskHistoryStore(rootDirectory: tempRoot)
        let legacyRecord = try XCTUnwrap(reloaded.load().first)
        XCTAssertNil(legacyRecord.turns)
        XCTAssertNil(legacyRecord.auditEvents)
        XCTAssertNil(legacyRecord.configSnapshot)
        XCTAssertEqual(legacyRecord.goal, "高分屏点击", "旧 JSON 缺少新字段仍应正常解码")
    }

    func testStartTaskBeginsNewMemoryBoundaryDroppingPreviousTaskImages() async {
        let llm = FakeLlm(fastResponses: ["done \"一\"\n", "done \"二\"\n"])
        let harness = AppTestHarness(settings: settings(), llm: llm)
        let model = harness.model

        model.taskInput = "第一件事"
        model.startTask()
        let first = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "一") && !model.isRunning
        }
        XCTAssertTrue(first, "实际阶段：\(model.phase)")
        XCTAssertTrue(harness.container.brain.memory.hasTaskBoundary, "startTask 应标记跨任务边界")
        XCTAssertEqual(harness.container.brain.memory.currentTaskGeneration, 1)

        model.taskInput = "第二件事"
        model.startTask()
        let second = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "二") && !model.isRunning
        }
        XCTAssertTrue(second, "实际阶段：\(model.phase)")
        XCTAssertEqual(harness.container.brain.memory.currentTaskGeneration, 2)
        XCTAssertEqual(llm.fastMessages.count, 2)
        let secondMessages = llm.fastMessages[1]
        XCTAssertTrue(secondMessages.contains { $0.text.contains("[NEW TASK]") && $0.text.contains("第二件事") },
                      "新任务提示词应含 [NEW TASK] 边界与当前目标")
        XCTAssertTrue(secondMessages.contains { $0.text.contains("[previous task screenshot omitted]") },
                      "上一任务截图应降级为文本占位")
        XCTAssertEqual(secondMessages.filter { $0.imageJPEGBase64 != nil }.count, 1,
                       "只应为当前任务的新截图附带图片，不带上一任务图片")
        XCTAssertTrue(secondMessages.contains { $0.text.contains("第一件事") || $0.text.contains("User goal: 第一件事") },
                      "跨任务文本上下文保留")
        XCTAssertFalse(harness.historyStore.storedScreenshotReferences.isEmpty,
                       "两任务截图仍正常落盘历史")
    }

    func testOldCheckoutPageIsBlockedInNewTaskAfterMemoryBoundary() async {
        let llm = FakeLlm(fastResponses: ["say \"上一任务完成\"\n", "click 200 400\n"])
        let harness = AppTestHarness(settings: settings(), llm: llm)
        let model = harness.model

        // 任务一：正常完成，留下截图与文本上下文
        model.taskInput = "先看看通知"
        model.startTask()
        let first = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "上一任务完成") && !model.isRunning
        }
        XCTAssertTrue(first, "实际阶段：\(model.phase)")

        // 任务二：画面仍停留在旧结算页（「极速支付」按钮在点击点下方），用户目标未明确授权支付
        harness.executor.paymentInspection = .sensitive(
            PaymentControlMatch(label: "极速支付", frame: PaymentFrame(x: 0, y: 0, width: 600, height: 1200)),
            visibleSensitiveLabels: ["极速支付"]
        )
        model.taskInput = "打开购物车看看"
        model.startTask()
        let failed = await waitUntil(timeout: 5) {
            if case .failed = model.phase { return !model.isRunning }
            return false
        }
        XCTAssertTrue(failed, "旧结算页敏感按钮应被支付闸门拦截，实际阶段：\(model.phase)")
        XCTAssertTrue(harness.executor.executed.isEmpty, "敏感支付按钮不得执行点击")
        XCTAssertEqual(harness.executor.startCount, 0)
        XCTAssertTrue(model.steps.contains {
            $0.kind == .warning && $0.text.contains("极速支付") && $0.text.contains("已拦截")
        })
        XCTAssertTrue(model.caption.contains("需要你明确确认"), "实际：\(model.caption)")
        if case .failed(let message) = model.phase {
            XCTAssertTrue(message.contains("需要用户确认支付"), "实际：\(message)")
        }
        let messages = harness.container.brain.memory.buildOpenAIMessages()
        XCTAssertTrue(messages.contains { $0.text.contains("[NEW TASK]") })
        XCTAssertTrue(messages.contains { $0.text.contains("[PAYMENT BLOCKED]") && $0.text.contains("极速支付") })
        XCTAssertTrue(messages.contains { $0.text.contains("left over from an earlier task") },
                      "支付拦截指导应覆盖旧结算页场景")
        XCTAssertTrue(messages.contains { $0.text.contains("[previous task screenshot omitted]") })
    }
}
