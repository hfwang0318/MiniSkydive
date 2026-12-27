import AVFoundation
import Foundation
import Observation

/// 静音音频后台保活器。
///
/// 机制：把 `AVAudioSession` 设为 `.playback` + `.mixWithOthers`（不抢占其他 App 音频、
/// 不接管 Now Playing、不闪避），用 `AVAudioEngine` + `AVAudioPlayerNode` 循环播放
/// 全零 PCM buffer，音量置 0。只要音频会话保持活跃，App 在后台就不会被系统挂起
/// （配合 Info.plist 的 `UIBackgroundModes: audio`）。
///
/// 生命周期事件：
/// - 来电/Siri 等打断（`interruptionNotification`）：`.began` 时暂停，`.ended` 后重新激活
///   会话并重启引擎；
/// - 音频路由变化（`routeChangeNotification`）：重新配置并重启；
/// - 媒体服务重置（`mediaServicesResetNotification`）：丢弃旧引擎与节点，重建后重启。
///
/// 所有恢复动作都幂等；失败会写入 `lastError` 并在短暂延迟后重试，`stop()` 后不再重试。
@MainActor
@Observable
final class SilentAudioKeeper {

    // MARK: - 对外状态

    /// 静音引擎当前是否真正在运行。
    private(set) var isRunning: Bool = false
    /// 最近一次启动/恢复失败的原因；成功后清空。
    private(set) var lastError: String?

    // MARK: - 内部状态

    @ObservationIgnored private let factory: () -> SilentAudioDriving
    @ObservationIgnored private let retryDelays: [TimeInterval]
    @ObservationIgnored private var driver: SilentAudioDriving

    /// 用户期望的运行状态（与 `isRunning` 区分：`isRunning` 反映引擎实际状态）。
    @ObservationIgnored private var wantsRunning = false
    @ObservationIgnored private var isInterrupted = false
    @ObservationIgnored private var isRecovering = false
    @ObservationIgnored private var retryIndex = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?

    // MARK: - 初始化

    /// 生产环境入口：使用真实的 `AVAudioEngine` 驱动。
    convenience init() {
        self.init(factory: { AVAudioKeeperDriver() }, retryDelays: [0.6, 1.0])
    }

    /// 测试入口：可注入假驱动、关闭重试延迟。
    init(factory: @escaping () -> SilentAudioDriving,
         retryDelays: [TimeInterval] = [0.6, 1.0]) {
        self.factory = factory
        self.retryDelays = retryDelays
        self.driver = factory()
    }

    deinit {
        recoveryTask?.cancel()
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        driver.stopPlayback()
    }

    // MARK: - 对外动作

    /// 开始保活。已在运行则空操作；失败时记录 `lastError` 并按 `retryDelays` 自动重试。
    func start() {
        wantsRunning = true
        guard !isRunning, !isRecovering else { return }
        registerObserversIfNeeded()
        recoveryTask?.cancel()
        recoveryTask = nil
        retryIndex = 0
        attemptStart()
    }

    /// 停止保活：停引擎、移除观察者、关闭音频会话。幂等。
    func stop() {
        // 从未启动或已经停止时直接返回，避免重复触碰音频会话。
        guard wantsRunning || isRunning || recoveryTask != nil || !observers.isEmpty else { return }
        wantsRunning = false
        isInterrupted = false
        recoveryTask?.cancel()
        recoveryTask = nil
        retryIndex = 0
        removeObservers()
        driver.stopPlayback()
        driver.deactivateSession()
        isRunning = false
    }

    /// 便捷开关：`enabled == true` 且未运行时启动，否则停止。
    func setActive(enabled: Bool) {
        if enabled {
            if !isRunning { start() }
        } else {
            stop()
        }
    }

    // MARK: - 启动与恢复

    private func attemptStart() {
        guard wantsRunning else { return }
        guard !isRecovering else { return }
        isRecovering = true
        defer { isRecovering = false }

        do {
            try driver.activateSession()
            try driver.startPlayback()
            isRunning = true
            isInterrupted = false
            lastError = nil
            retryIndex = 0
        } catch {
            isRunning = false
            lastError = "音频保活启动失败：\(Self.describe(error))"
            scheduleRetryIfNeeded()
        }
    }

    private func scheduleRetryIfNeeded() {
        guard wantsRunning, !isInterrupted, retryIndex < retryDelays.count else { return }
        let delay = retryDelays[retryIndex]
        retryIndex += 1
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.recoveryTask = nil
            self.attemptStart()
        }
    }

    /// 幂等恢复：停掉旧播放、重新激活会话并启动引擎；失败时交给重试逻辑。
    private func recover() {
        guard wantsRunning else { return }
        recoveryTask?.cancel()
        recoveryTask = nil
        retryIndex = 0
        isRunning = false
        driver.stopPlayback()
        attemptStart()
    }

    // MARK: - 通知处理

    private func registerObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleInterruption(note)
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleRouteChange(note)
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
        })

        // 保留引用，避免误以为 session 未使用；实际监听使用 nil object 以覆盖共享会话。
        _ = session
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for token in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            guard wantsRunning else { return }
            isInterrupted = true
            recoveryTask?.cancel()
            recoveryTask = nil
            driver.stopPlayback()
            isRunning = false
        case .ended:
            guard wantsRunning else { return }
            // 无论 interruption options 是否包含 .shouldResume 都尝试恢复，
            // 系统只给出建议，用户在 App 内明确开启了保活时以用户意愿为准。
            isInterrupted = false
            recover()
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ note: Notification) {
        guard wantsRunning, !isInterrupted else { return }
        let raw = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
        let reason = raw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
        switch reason {
        case .newDeviceAvailable,
             .oldDeviceUnavailable,
             .categoryChange,
             .override,
             .routeConfigurationChange,
             .wakeFromSleep,
             .noSuitableRouteForCategory:
            recover()
        default:
            break
        }
    }

    private func handleMediaServicesReset() {
        guard wantsRunning else { return }
        // 媒体服务重置后旧引擎与节点不可再用，必须整体重建。
        recoveryTask?.cancel()
        recoveryTask = nil
        isRunning = false
        driver.stopPlayback()
        driver = factory()
        recover()
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if let reason = nsError.localizedFailureReason, !reason.isEmpty {
            return reason
        }
        let message = nsError.localizedDescription
        return message.isEmpty ? "未知错误" : message
    }
}

// MARK: - 驱动抽象

/// 静音播放驱动：把 AVAudioSession/AVAudioEngine 细节与状态机解耦，方便测试注入。
protocol SilentAudioDriving: AnyObject {
    /// 配置 `.playback` + `.mixWithOthers` 并激活会话。
    func activateSession() throws
    /// 启动/重启静音循环播放。
    func startPlayback() throws
    /// 停止播放并停止引擎（不关闭会话）。
    func stopPlayback()
    /// 关闭音频会话并通知其他 App。
    func deactivateSession()
}

// MARK: - 真实 AVAudioEngine 驱动

/// 使用 `AVAudioEngine` + `AVAudioPlayerNode` 循环调度全零 buffer 的实现。
/// 只在主线程被 `SilentAudioKeeper` 调用；buffer 播完回调从音频线程转到内部串行队列续播。
final class AVAudioKeeperDriver: SilentAudioDriving {

    /// 单块静音 buffer 时长（秒）。越短调度越频繁，0.75s 在省电与及时续播之间折中。
    private let bufferDuration: TimeInterval = 0.75

    private let lock = NSLock()
    private let schedulingQueue = DispatchQueue(label: "ai.miniskydive.audio.schedule", qos: .utility)

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var isAttached = false
    private var buffer: AVAudioPCMBuffer?
    private var playing = false

    // MARK: SilentAudioDriving

    func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
    }

    func startPlayback() throws {
        setPlaying(false)
        player.stop()
        if engine.isRunning {
            engine.stop()
        }

        let session = AVAudioSession.sharedInstance()
        let outputFormat = engine.outputNode.outputFormat(forBus: 0)
        guard outputFormat.channelCount > 0, outputFormat.sampleRate > 0 else {
            throw NSError(
                domain: "ai.miniskydive.audio",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "没有可用的音频输出设备"]
            )
        }

        let sampleRate = outputFormat.sampleRate > 0 ? outputFormat.sampleRate : max(session.sampleRate, 44_100)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw NSError(
                domain: "ai.miniskydive.audio",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "无法创建静音音频格式"]
            )
        }

        if !isAttached {
            engine.attach(player)
            isAttached = true
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        player.volume = 0

        guard let silentBuffer = Self.makeSilentBuffer(format: format, duration: bufferDuration) else {
            throw NSError(
                domain: "ai.miniskydive.audio",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "无法创建静音音频缓冲"]
            )
        }
        lock.lock()
        buffer = silentBuffer
        lock.unlock()

        engine.prepare()
        try engine.start()

        setPlaying(true)
        player.play()
        schedule(silentBuffer)
    }

    func stopPlayback() {
        setPlaying(false)
        player.stop()
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
    }

    func deactivateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: 循环调度

    private func setPlaying(_ value: Bool) {
        lock.lock()
        playing = value
        lock.unlock()
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        let node = player
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.bufferDidFinish()
        }
    }

    /// 一块播完后，若仍在运行且引擎在跑，就继续调度下一块，让音频会话持续活跃。
    private func bufferDidFinish() {
        schedulingQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillPlaying = self.playing
            let nextBuffer = self.buffer
            self.lock.unlock()
            guard stillPlaying, let nextBuffer, self.engine.isRunning else { return }
            let node = self.player
            node.scheduleBuffer(nextBuffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.bufferDidFinish()
            }
        }
    }

    // MARK: 工具

    private static func makeSilentBuffer(format: AVAudioFormat, duration: TimeInterval) -> AVAudioPCMBuffer? {
        let frameCount = AVAudioFrameCount(max(1, format.sampleRate * duration))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        if let channels = buffer.floatChannelData {
            let byteCount = Int(frameCount) * MemoryLayout<Float>.size
            for channel in 0..<Int(format.channelCount) {
                memset(channels[channel], 0, byteCount)
            }
        } else if let channels = buffer.int16ChannelData {
            let byteCount = Int(frameCount) * MemoryLayout<Int16>.size
            for channel in 0..<Int(format.channelCount) {
                memset(channels[channel], 0, byteCount)
            }
        } else if let channels = buffer.int32ChannelData {
            let byteCount = Int(frameCount) * MemoryLayout<Int32>.size
            for channel in 0..<Int(format.channelCount) {
                memset(channels[channel], 0, byteCount)
            }
        }
        return buffer
    }
}
