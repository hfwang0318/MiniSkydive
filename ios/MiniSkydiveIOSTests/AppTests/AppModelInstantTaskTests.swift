import XCTest
@testable import MiniSkydiveIOS

/// App 层装配验证：生产默认开启零模型即时快路径，简单「打开 App」任务无需调用模型即可完成。
@MainActor
final class AppModelInstantTaskTests: XCTestCase {

    func testOpenAppTaskCompletesImmediatelyWithoutCallingModel() async {
        let llm = FakeLlm(fastResponses: ["click 1 2\n"])
        let harness = AppTestHarness(llm: llm, instantCommandsEnabled: true)
        let model = harness.model
        model.taskInput = "打开备忘录"

        model.startTask()
        let finished = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开备忘录") && !model.isRunning
        }
        XCTAssertTrue(finished, "即时快路径应直接完成，当前阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 0, "不应调用快速模型")
        XCTAssertEqual(llm.reflectCallCount, 0, "不应进入慢校验")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0, "即时快路径无需截图")
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(harness.executor.executed.first?.verb, .open_app)
        XCTAssertEqual(harness.executor.executed.first?.text, "备忘录")
        XCTAssertEqual(model.caption, "已打开备忘录")
        XCTAssertNil(model.statusMessage, "正常完成不应有错误横幅")
        XCTAssertTrue(model.steps.contains { $0.kind == .action && $0.text == "open_app \"备忘录\"" })
        XCTAssertTrue(model.steps.contains { $0.kind == .result })
        XCTAssertFalse(model.steps.contains { $0.kind == .model }, "不应出现模型指令步骤")
    }

    func testOpenAppInstantFailureFallsBackToModelAndCompletes() async {
        let llm = FakeLlm(fastResponses: ["say \"没有找到这个应用\"\n"])
        let executor = FakeExecutor(error: AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：微信"))
        let harness = AppTestHarness(llm: llm, executor: executor, instantCommandsEnabled: true)
        let model = harness.model
        model.taskInput = "打开微信"

        model.startTask()
        let finished = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "没有找到这个应用") && !model.isRunning
        }
        XCTAssertTrue(finished, "即时执行失败应回落模型并完成，当前阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 1, "失败后应交给模型流程处理")
        XCTAssertEqual(llm.reflectCallCount, 0)
        XCTAssertGreaterThanOrEqual(harness.screenshotSource.captureCount, 1)
        XCTAssertTrue(model.steps.contains { $0.kind == .warning && $0.text.contains("即时执行失败") })
        XCTAssertEqual(model.caption, "没有找到这个应用")
    }
}
