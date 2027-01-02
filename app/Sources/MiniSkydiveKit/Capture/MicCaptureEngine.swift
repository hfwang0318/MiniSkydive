import AVFoundation
import CoreAudio
import Foundation

/// All hardware calls, including observer registration, belong to the control queue.
protocol MicSource: AnyObject {
    var route: RouteKey? { get }
    var running: Bool { get }
    var permission: AVAuthorizationStatus { get }
    func requestPermission(_ completion: @escaping (Bool) -> Void)
    func monitor(_ route: RouteKey?, queue: DispatchQueue, changed: @escaping () -> Void)
    func start(_ route: RouteKey, backend: RouteKey.Backend, samples: MicSamples,
               changed: @escaping (Bool) -> Void) throws
    func stop()
}

private final class SystemMicSource: MicSource {
    private enum Failure: Error { case device, format }
    private var listeners: [MicListener] = []
    private var observers: [NSObjectProtocol] = []
    // Park the engine across restarts. Destroying a VoiceProcessingIO graph during
    // route churn can crash in AUGraphNodeIOV3::DeallocateInputBlock (Issue #21).
    private var voiceEngine: AVAudioEngine?
    private var voiceNode: AVAudioInputNode?
    private var tapInstalled = false
    private var session: AVCaptureSession?
    private var output: AVCaptureAudioDataOutput?
    private var delegate: MicSamples?

    var route: RouteKey? { MicTopology.snapshot() }
    var running: Bool {
        if let session { return session.isRunning }
        return voiceEngine?.isRunning == true && voiceNode?.isVoiceProcessingEnabled == true &&
               voiceNode?.isVoiceProcessingBypassed == false
    }
    var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    func requestPermission(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: completion)
    }

    func monitor(_ route: RouteKey?, queue: DispatchQueue, changed: @escaping () -> Void) {
        for index in listeners.indices { listeners[index].remove() }
        listeners.removeAll()
        listeners = MicListener.install(route: route, queue: queue, changed: changed)
    }

    private func observe(_ name: Notification.Name, _ object: AnyObject, _ action: @escaping () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { _ in
            action()
        })
    }

    func start(_ route: RouteKey, backend: RouteKey.Backend, samples: MicSamples,
               changed: @escaping (Bool) -> Void) throws {
        guard route.input.usable, self.route == route else { throw Failure.device }
        delegate = samples
        switch backend {
        case .voiceIO:
            try startVoice(route, samples: samples, changed: changed)
        case .captureSession:
            try startDirect(route, samples: samples, changed: changed)
        case .waiting:
            throw Failure.device
        }
    }

    private func startVoice(_ route: RouteKey, samples: MicSamples, changed: @escaping (Bool) -> Void) throws {
        func valid(_ format: AVAudioFormat) -> Bool {
            format.sampleRate.isFinite && format.sampleRate > 0 && format.channelCount > 0
        }
        let engine = voiceEngine ?? AVAudioEngine()
        voiceEngine = engine
        guard self.route == route else { throw Failure.device } // #27: never touch inputNode without a mic
        let node = engine.inputNode
        voiceNode = node
        guard valid(node.inputFormat(forBus: 0)) else { throw Failure.format }
        try node.setVoiceProcessingEnabled(true)
        node.isVoiceProcessingBypassed = false
        node.isVoiceProcessingAGCEnabled = true
        if #available(macOS 14.0, *) {
            node.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = node.outputFormat(forBus: 0)
        guard valid(node.inputFormat(forBus: 0)), valid(format), node.isVoiceProcessingEnabled,
              !node.isVoiceProcessingBypassed, self.route == route else { throw Failure.format }
        observe(.AVAudioEngineConfigurationChange, engine) { changed(false) }
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount((format.sampleRate * 0.1).rounded()),
                        format: nil) { [weak samples] buffer, _ in samples?.voice(buffer) }
        tapInstalled = true
        engine.prepare()
        try engine.start()
    }

    private func startDirect(_ route: RouteKey, samples: MicSamples, changed: @escaping (Bool) -> Void) throws {
        guard let device = AVCaptureDevice(uniqueID: route.input.uid), device.isConnected,
              device.hasMediaType(.audio) else { throw Failure.device }
        let input = try AVCaptureDeviceInput(device: device)
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        self.session = session
        self.output = output
        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard session.canAddInput(input) else { throw Failure.device }
            session.addInput(input)
            guard session.canAddOutput(output) else { throw Failure.format }
            session.addOutput(output)
            output.setSampleBufferDelegate(samples, queue: samples.queue)
        }
        observe(AVCaptureDevice.wasDisconnectedNotification, device) { changed(true) }
        observe(AVCaptureSession.runtimeErrorNotification, session) { changed(true) }
        observe(AVCaptureSession.didStopRunningNotification, session) { changed(true) }
        observe(AVCaptureSession.wasInterruptedNotification, session) { changed(false) }
        observe(AVCaptureSession.interruptionEndedNotification, session) { changed(false) }
        guard device.isConnected, self.route == route else { throw Failure.device }
        session.startRunning()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        for index in listeners.indices { listeners[index].remove() }
        listeners.removeAll()
        output?.setSampleBufferDelegate(nil, queue: nil)
        session?.stopRunning()
        session = nil
        output = nil
        if let node = voiceNode {
            if tapInstalled { node.removeTap(onBus: 0) }
            tapInstalled = false
            voiceEngine?.stop()
            if node.isVoiceProcessingEnabled {
                do { try node.setVoiceProcessingEnabled(false) }
                catch { NSLog("MiniSkydive: could not disable voice processing (%@)", error.localizedDescription) }
            }
            voiceNode = nil
        }
        delegate = nil
    }
}

struct MicHealth {
    let started: TimeInterval
    private(set) var lastCallback: TimeInterval?
    private(set) var lastPCM: TimeInterval?

    mutating func received(_ data: Data?, at time: TimeInterval) -> Bool {
        lastCallback = time
        guard let data, !data.isEmpty, data.count.isMultiple(of: 2) else { return false }
        lastPCM = time
        return true
    }

    func stalled(at time: TimeInterval) -> Bool { time - (lastPCM ?? started) >= 2 }
}

/// 24 kHz mono PCM16. Native startup, teardown, recovery and publication are serialized.
/// Callbacks never run under the status lock or on the audio tap thread.
public final class MicCaptureEngine {
    private struct Status {
        var running = false
        var restarting = false
        var voice = false
        var stalled = false
        var muted = false
        var echoCancellation = true
        var chunk: ((Data, Float) -> Void)?
        var error: ((String) -> Void)?
        var voiceChanged: ((Bool) -> Void)?
    }

    private let lock = NSLock()
    private var status = Status()
    public var onPCMChunk: ((Data, Float) -> Void)? {
        get { lock.withLock { status.chunk } }
        set { lock.withLock { status.chunk = newValue } }
    }
    public var onError: ((String) -> Void)? {
        get { lock.withLock { status.error } }
        set { lock.withLock { status.error = newValue } }
    }
    public var onVoiceProcessingChanged: ((Bool) -> Void)? {
        get { lock.withLock { status.voiceChanged } }
        set { lock.withLock { status.voiceChanged = newValue } }
    }
    public var isRunning: Bool { lock.withLock { status.running } }
    public var isRestarting: Bool { lock.withLock { status.restarting } }
    public var voiceProcessingActive: Bool { lock.withLock { status.voice } }
    // The existing Retry banner now signals missing delivery, never digital silence.
    public var isDeliveringZeroSilence: Bool { lock.withLock { status.stalled } }
    public var isMuted: Bool {
        get { lock.withLock { status.muted } }
        set {
            guard newValue != isMuted else { return }
            lock.withLock { status.muted = newValue }
            control.async { [weak self] in self?.packets = MicPackets() }
        }
    }
    public var echoCancellation: Bool {
        get { lock.withLock { status.echoCancellation } }
        set {
            guard newValue != echoCancellation else { return }
            lock.withLock { status.echoCancellation = newValue }
            control.async { [weak self] in
                guard let self, self.wantsCapture else { return }
                self.begin()
            }
        }
    }

    private let control: DispatchQueue
    private let queueKey = DispatchSpecificKey<Bool>()
    private let source: MicSource
    private let inputCheck: (() -> Bool)?
    private var wantsCapture = false
    private var generation: UInt64 = 0
    private var route: RouteKey?
    private var failedVoiceRoute: RouteKey?
    private var backend: RouteKey.Backend = .waiting
    private var health: MicHealth?
    private var packets = MicPackets()
    private var watchdog: DispatchSourceTimer?
    private var pending: DispatchWorkItem?
    private var failures = 0
    private let clock: () -> TimeInterval

    public static func systemHasDefaultAudioInputDevice() -> Bool {
        MicTopology.snapshot()?.input.usable == true
    }

    public convenience init() { self.init(source: SystemMicSource()) }

    public convenience init(defaultInputDeviceAvailable: @escaping () -> Bool) {
        self.init(source: SystemMicSource(), inputCheck: defaultInputDeviceAvailable)
    }

    init(source: MicSource, inputCheck: (() -> Bool)? = nil,
         control: DispatchQueue = DispatchQueue(label: "ai.miniskydive.mic.control", qos: .userInitiated),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.control = control
        self.clock = clock
        self.source = source
        self.inputCheck = inputCheck
        control.setSpecific(key: queueKey, value: true)
    }

    deinit {
        watchdog?.cancel()
        pending?.cancel()
        source.stop()
    }

    public func start() { request(retry: false) }
    public func retry() { request(retry: true) }
    public func ensureHealthy() { request(retry: false) }

    private let noDevice = "No default microphone input device found — check System Settings → Sound → Input"
    private let denied = "Microphone permission denied — check System Settings → Privacy & Security → Microphone"

    private func request(retry: Bool) {
        // Preserve synchronous reporting for callers supplying a no-device guard.
        if inputCheck?() == false {
            stop()
            onError?(noDevice)
            return
        }
        control.async { [weak self] in
            guard let self else { return }
            if retry {
                self.failedVoiceRoute = nil
                self.failures = 0
            } else if self.wantsCapture {
                self.checkHealth(checkRoute: true)
                return
            }
            self.wantsCapture = true
            self.begin()
        }
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil { shutdown() }
        else { control.sync { shutdown() } }
    }

    private func shutdown() {
        wantsCapture = false
        failedVoiceRoute = nil
        failures = 0
        invalidate()
        route = nil
    }

    private func publish(running: Bool, voice: Bool, stalled: Bool = false) {
        let changed = lock.withLock {
            let changed = status.voice != voice
            status.running = running
            status.restarting = wantsCapture && !running
            status.stalled = stalled
            status.voice = voice
            return changed
        }
        if changed { onVoiceProcessingChanged?(voice) }
    }

    private func invalidate() {
        generation &+= 1
        pending?.cancel()
        pending = nil
        watchdog?.cancel()
        watchdog = nil
        health = nil
        packets = MicPackets()
        backend = .waiting
        publish(running: false, voice: false, stalled: wantsCapture && isDeliveringZeroSilence)
        source.stop()
    }

    private func begin(fallbackFrom failed: RouteKey? = nil) {
        invalidate()
        guard wantsCapture else { return }
        let gen = generation
        let next = inputCheck?() == false ? nil : source.route
        if next != route {
            failedVoiceRoute = nil
            failures = 0
        }
        route = next
        // Only the same route may fall straight through to direct capture.
        // A different route needs time to settle before trying VoiceProcessingIO again.
        if let failed, failed != next {
            schedule(after: 0.4)
            return
        }
        guard let next, next.input.usable else {
            recover(noDevice)
            return
        }
        monitorRoute()
        switch source.permission {
        case .authorized: break
        case .notDetermined:
            source.requestPermission { [weak self] granted in
                self?.control.async { [weak self] in
                    guard let self, self.generation == gen, self.wantsCapture else { return }
                    if granted { self.begin() } else { self.permissionDenied() }
                }
            }
            return
        default:
            permissionDenied()
            return
        }
        backend = next.backend(echoCancellation: echoCancellation, failedVoiceRoute: failedVoiceRoute)
        let samples = MicSamples(control: control) { [weak self] data, time in
            self?.received(data, at: time, generation: gen)
        }
        do {
            try source.start(next, backend: backend, samples: samples) { [weak self] forced in
                self?.control.async { [weak self] in self?.changed(gen, forced: forced) }
            }
            guard source.running else {
                recover("Microphone did not start — check the input device")
                return
            }
        } catch {
            recover("Microphone failed to start — check System Settings → Sound → Input")
            return
        }
        health = MicHealth(started: clock())
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self, self.generation == gen else { return }
            self.checkHealth()
        }
        watchdog = timer
        timer.resume()
    }

    private func permissionDenied() {
        shutdown()
        onError?(denied)
    }

    private func received(_ data: Data?, at time: TimeInterval, generation gen: UInt64) {
        guard gen == generation, wantsCapture, health?.received(data, at: time) == true,
              let data else { return }
        failures = 0
        if !isRunning {
            guard source.running else {
                changed(gen, forced: true)
                return
            }
            publish(running: true, voice: backend == .voiceIO)
        }
        guard !isMuted else { packets = MicPackets(); return }
        for (pcm, level) in packets.append(data) {
            guard generation == gen, !isMuted else { return }
            onPCMChunk?(pcm, level)
        }
    }

    private func checkHealth(checkRoute: Bool = false) {
        guard wantsCapture, let health else { return }
        if !source.running || health.stalled(at: clock()) {
            recover(health.lastCallback == nil ? "No microphone callbacks — check the input device" :
                        "Microphone stopped delivering PCM — check the input device")
        } else if checkRoute {
            changed(generation, forced: false)
        }
    }

    private func monitorRoute() {
        let gen = generation
        source.monitor(route, queue: control) { [weak self] in
            // Never tear down listeners from within the CoreAudio block itself.
            self?.control.async { [weak self] in self?.changed(gen, forced: false) }
        }
    }

    private func changed(_ gen: UInt64, forced: Bool) {
        guard wantsCapture, gen == generation else { return }
        let next = source.route
        if next != route {
            invalidate()
            route = next
            failedVoiceRoute = nil
            failures = 0
            schedule(after: 0.4)
        } else if forced || (health != nil && !source.running) {
            recover("Microphone stopped — check the input device")
        }
    }

    private func recover(_ message: String) {
        if backend == .voiceIO, let route {
            failedVoiceRoute = route
            begin(fallbackFrom: route)
            return
        }
        failures = min(5, failures + 1)
        invalidate()
        guard wantsCapture else { return }
        publish(running: false, voice: false, stalled: failures >= 2)
        if failures == 1 || failures == 2 { onError?(message) }
        schedule(after: min(5, 0.4 * pow(2, Double(failures - 1))))
    }

    private func schedule(after delay: TimeInterval) {
        guard wantsCapture else { return }
        monitorRoute()
        let gen = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wantsCapture, self.generation == gen else { return }
            self.begin()
        }
        pending = work
        control.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
