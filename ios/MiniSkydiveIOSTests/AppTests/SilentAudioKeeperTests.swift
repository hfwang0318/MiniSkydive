import AVFoundation
import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class SilentAudioKeeperTests: XCTestCase {

    // MARK: - 状态机（注入假驱动）

    func testStartSucceedsWithWorkingDriver() {
        let driver = FakeAudioDriver()
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [])

        XCTAssertFalse(keeper.isRunning, "初始不应在运行")
        XCTAssertNil(keeper.lastError)

        keeper.start()

        XCTAssertTrue(keeper.isRunning, "驱动成功时 start() 后应在运行")
        XCTAssertNil(keeper.lastError, "成功后不应有错误")
        XCTAssertEqual(driver.activateCount, 1, "应激活一次音频会话")
        XCTAssertEqual(driver.startSuccessCount, 1, "应启动一次静音播放")

        // 重复 start 不应重复激活
        keeper.start()
        XCTAssertTrue(keeper.isRunning)
        XCTAssertEqual(driver.activateCount, 1, "已在运行时再次 start() 应为空操作")

        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
        XCTAssertGreaterThanOrEqual(driver.stopCount, 1, "stop() 应停止播放")
        XCTAssertEqual(driver.deactivateCount, 1, "stop() 应关闭音频会话")
    }

    func testStopIsIdempotent() {
        let driver = FakeAudioDriver()
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [])

        // 从未启动时 stop 也是安全的空操作
        keeper.stop()
        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
        XCTAssertEqual(driver.deactivateCount, 0, "未启动过时不应触碰音频会话")

        keeper.start()
        XCTAssertTrue(keeper.isRunning)

        keeper.stop()
        keeper.stop()
        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
        XCTAssertEqual(driver.deactivateCount, 1, "重复 stop() 只应关闭一次音频会话")
    }

    func testStartFailureRecordsLastErrorAndCanRetry() {
        let driver = FakeAudioDriver(startError: FakeAudioDriver.SimulatedError(message: "没有音频输出设备"))
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [])

        keeper.start()

        XCTAssertFalse(keeper.isRunning, "启动失败时不应标记为运行中")
        XCTAssertNotNil(keeper.lastError, "启动失败必须记录错误")
        XCTAssertTrue(keeper.lastError?.contains("音频保活启动失败") ?? false, "错误文案应说明是保活启动失败，实际：\(keeper.lastError ?? "nil")")
        XCTAssertTrue(keeper.lastError?.contains("没有音频输出设备") ?? false, "错误文案应包含底层原因")
        XCTAssertEqual(driver.startAttemptCount, 1)

        keeper.stop()
        XCTAssertFalse(keeper.isRunning)

        // 修复驱动后再次 start 应成功并清空 lastError
        driver.startError = nil
        keeper.start()
        XCTAssertTrue(keeper.isRunning, "重试成功后应进入运行状态")
        XCTAssertNil(keeper.lastError, "成功后应清空 lastError")
        XCTAssertEqual(driver.startSuccessCount, 1)

        keeper.stop()
    }

    func testActivateFailureRecordsError() {
        let driver = FakeAudioDriver(activateError: FakeAudioDriver.SimulatedError(message: "会话激活被拒绝"))
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [])

        keeper.start()

        XCTAssertFalse(keeper.isRunning)
        XCTAssertTrue(keeper.lastError?.contains("会话激活被拒绝") ?? false)
        XCTAssertEqual(driver.startAttemptCount, 0, "会话激活失败后不应继续启动引擎")

        keeper.stop()
    }

    func testAutomaticRetryRecoversAfterTransientFailure() async {
        let driver = FakeAudioDriver(failStartAttempts: 1)
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [0.05, 0.08])

        keeper.start()

        XCTAssertFalse(keeper.isRunning, "首次失败应立即记录错误")
        XCTAssertNotNil(keeper.lastError)

        let recovered = await waitUntil(timeout: 2) { keeper.isRunning }
        XCTAssertTrue(recovered, "短暂延迟后应自动重试并恢复运行")
        XCTAssertNil(keeper.lastError, "重试成功后应清空 lastError")
        XCTAssertEqual(driver.startAttemptCount, 2, "应尝试两次启动")

        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
    }

    func testStopCancelsPendingRetry() async {
        let driver = FakeAudioDriver(startError: FakeAudioDriver.SimulatedError(message: "始终失败"))
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [0.06, 0.06])

        keeper.start()
        XCTAssertEqual(driver.startAttemptCount, 1)

        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
        XCTAssertNotNil(keeper.lastError, "stop() 不应抹掉上一次失败原因")

        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(driver.startAttemptCount, 1, "stop() 后不应再自动重试")
    }

    func testSetActiveTogglesState() {
        let driver = FakeAudioDriver()
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: [])

        keeper.setActive(enabled: true)
        XCTAssertTrue(keeper.isRunning, "setActive(true) 应启动保活")
        let activations = driver.activateCount

        keeper.setActive(enabled: true)
        XCTAssertEqual(driver.activateCount, activations, "已在运行时 setActive(true) 不应重复启动")

        keeper.setActive(enabled: false)
        XCTAssertFalse(keeper.isRunning, "setActive(false) 应停止保活")
        XCTAssertEqual(driver.deactivateCount, 1)

        keeper.setActive(enabled: false)
        XCTAssertEqual(driver.deactivateCount, 1, "重复 setActive(false) 应幂等")

        keeper.setActive(enabled: true)
        XCTAssertTrue(keeper.isRunning, "再次 setActive(true) 应重新启动")
        XCTAssertEqual(driver.startSuccessCount, 2)

        keeper.stop()
    }

    func testMediaServicesResetRebuildsDriver() async {
        // 工厂每次返回新驱动，用于验证媒体服务重置后会重建驱动。
        final class DriverFactoryBox {
            var drivers: [FakeAudioDriver] = []
            func make() -> FakeAudioDriver {
                let d = FakeAudioDriver()
                drivers.append(d)
                return d
            }
        }
        let box = DriverFactoryBox()
        let keeper = SilentAudioKeeper(factory: { box.make() }, retryDelays: [])

        keeper.start()
        XCTAssertTrue(keeper.isRunning)
        XCTAssertEqual(box.drivers.count, 1)

        // 模拟系统媒体服务重置通知：应重建驱动并重新开始播放。
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)

        let recovered = await waitUntil(timeout: 1.5) {
            box.drivers.count == 2 && keeper.isRunning
        }
        XCTAssertTrue(recovered, "媒体服务重置后应重建引擎并恢复运行")
        XCTAssertEqual(box.drivers.count, 2, "应通过工厂创建新驱动")
        XCTAssertGreaterThanOrEqual(box.drivers[0].stopCount, 1, "旧驱动应被停止")

        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
    }

    // MARK: - 真实 AVAudioEngine 驱动（模拟器/无音频设备环境下不崩溃）

    func testRealStartDoesNotCrashAndStopIsIdempotent() {
        let keeper = SilentAudioKeeper()
        XCTAssertFalse(keeper.isRunning)

        keeper.start()

        // 模拟器有音频输出时会在运行；没有音频设备时允许失败，但必须记录 lastError 而不是崩溃。
        if keeper.isRunning {
            XCTAssertNil(keeper.lastError, "运行中不应同时存在启动失败错误")
        } else {
            XCTAssertNotNil(keeper.lastError, "未在运行时必须记录失败原因")
        }

        keeper.stop()
        XCTAssertFalse(keeper.isRunning, "stop() 后必须为未运行状态")

        // 幂等：多次 stop 不应抛出异常或改变状态
        keeper.stop()
        keeper.stop()
        XCTAssertFalse(keeper.isRunning)
    }

    func testRealSetActiveFalseAndTrue() {
        let keeper = SilentAudioKeeper()
        keeper.setActive(enabled: false)
        XCTAssertFalse(keeper.isRunning)

        keeper.setActive(enabled: true)
        if !keeper.isRunning {
            XCTAssertNotNil(keeper.lastError, "启动失败时应给出原因")
        }
        keeper.setActive(enabled: false)
        XCTAssertFalse(keeper.isRunning)
    }
}
