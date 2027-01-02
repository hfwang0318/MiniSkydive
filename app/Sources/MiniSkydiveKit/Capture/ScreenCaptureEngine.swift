import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

public struct CapturedFrameMeta: Equatable, Sendable {
    public let sequence: UInt32
    public let displayId: Int
    public let displayBounds: [Int] // [originX, originY, widthPt, heightPt] in global Quartz logical points
    public let width: Int
    public let height: Int
    public let changedRect: [Int] // [x, y, w, h] in frame pixels
    public let changeRatio: Double // true fraction (0.0...1.0) of changed screen tiles
}

/// Fast grid-based visual change estimator on downsampled grayscale tiles.
public final class FrameDiffEstimator {
    private let gridW = 64
    private let gridH = 36
    private var previousLuma: [UInt8]?

    public init() {}

    public func reset() {
        previousLuma = nil
    }

    /// Estimate changed bounding box `[x, y, w, h]` AND true changed tile fraction `0.0...1.0`.
    public func changedMetrics(for cgImage: CGImage, frameWidth: Int, frameHeight: Int) -> (rect: [Int], ratio: Double) {
        guard frameWidth > 0, frameHeight > 0 else { return ([0, 0, 0, 0], 0.0) }
        let sample = Self.downsampleGrayscale(cgImage, width: gridW, height: gridH)
        defer { previousLuma = sample }
        guard let prev = previousLuma, prev.count == sample.count else {
            return ([0, 0, frameWidth, frameHeight], 1.0)
        }
        return Self.computeChangedMetrics(
            previous: prev,
            current: sample,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: frameWidth,
            frameHeight: frameHeight
        )
    }

    public static func computeChangedRect(
        previous: [UInt8],
        current: [UInt8],
        gridWidth: Int,
        gridHeight: Int,
        frameWidth: Int,
        frameHeight: Int,
        pixelThreshold: Int = 14
    ) -> [Int] {
        computeChangedMetrics(
            previous: previous,
            current: current,
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            frameWidth: frameWidth,
            frameHeight: frameHeight,
            pixelThreshold: pixelThreshold,
            skipMenuBarRow: false
        ).rect
    }

    public static func computeChangedMetrics(
        previous: [UInt8],
        current: [UInt8],
        gridWidth: Int,
        gridHeight: Int,
        frameWidth: Int,
        frameHeight: Int,
        pixelThreshold: Int = 15,
        skipMenuBarRow: Bool = true
    ) -> (rect: [Int], ratio: Double) {
        guard previous.count == current.count, previous.count == gridWidth * gridHeight else {
            return ([0, 0, frameWidth, frameHeight], 1.0)
        }
        var minX = gridWidth
        var minY = gridHeight
        var maxX = -1
        var maxY = -1
        var changedCount = 0
        // Skip row 0 (macOS menu-bar clock / ClashX speed meter) and bottom-center Floating Bar zone
        // when skipMenuBarRow is enabled so status/HUD updates never trigger false screen-watch diffs.
        let startY = (skipMenuBarRow && gridHeight > 4) ? 1 : 0
        let barYCut = Int(Double(gridHeight) * 0.76)
        let barXLo = Int(Double(gridWidth) * 0.22)
        let barXHi = Int(Double(gridWidth) * 0.78)

        for y in startY..<gridHeight {
            let row = y * gridWidth
            for x in 0..<gridWidth {
                if skipMenuBarRow && y >= barYCut && x >= barXLo && x < barXHi {
                    continue
                }
                let diff = abs(Int(current[row + x]) - Int(previous[row + x]))
                if diff >= pixelThreshold {
                    changedCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        if changedCount == 0 || maxX < minX || maxY < minY {
            return ([0, 0, 0, 0], 0.0)
        }

        let totalCells = max(1, (gridHeight - startY) * gridWidth)
        let ratio = min(1.0, Double(changedCount) / Double(totalCells))

        let scaleX = Double(frameWidth) / Double(gridWidth)
        let scaleY = Double(frameHeight) / Double(gridHeight)
        let rx = max(0, Int(floor(Double(minX) * scaleX)))
        let ry = max(0, Int(floor(Double(minY) * scaleY)))
        let rw = min(frameWidth - rx, max(1, Int(ceil(Double(maxX - minX + 1) * scaleX))))
        let rh = min(frameHeight - ry, max(1, Int(ceil(Double(maxY - minY + 1) * scaleY))))
        return ([rx, ry, rw, rh], ratio)
    }

    private static func downsampleGrayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        bytes.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return bytes
    }
}

/// Clean-room ScreenCaptureKit live screen stream producing JPEG frames and change metadata.
public final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    public var onFrame: ((Data, CapturedFrameMeta) -> Void)?
    public var onError: ((String) -> Void)?
    public var onActiveDisplayChanged: ((CGDirectDisplayID) -> Void)?

    public private(set) var latestFrameSize: CGSize = .zero
    public private(set) var activeDisplayId: CGDirectDisplayID = CGMainDisplayID()
    public private(set) var displayTarget: String = "auto" // "auto" (cursor-follow) | "<displayID>" | "1"/"2"
    public private(set) var isCapturing: Bool = false
    public private(set) var permissionDenied: Bool = false

    private let sampleQueue = DispatchQueue(label: "ai.miniskydive.capture", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let diffEstimator = FrameDiffEstimator()

    private var stream: SCStream?
    private var currentFilter: SCContentFilter?
    private var currentConfiguration: SCStreamConfiguration?
    private var sequenceLock = NSLock()
    private var sequence: UInt32 = 0
    private var hasEmittedFirstFrame: Bool = false
    private var includeOwnWindows: Bool = false
    private var maxEdge: Int = 1280
    private var jpegQuality: CGFloat = 0.58
    private var lastEmitTime: CFAbsoluteTime = 0
    private var lastDisplayCheckTime: CFAbsoluteTime = 0
    private var isSwitchingDisplay: Bool = false
    private let minIntervalSeconds: CFAbsoluteTime = 0.22 // up to ~4.5 FPS during motion

    public override init() {
        super.init()
    }

    /// Update capture max-edge resolution (`640...3840`) and JPEG quality (`30...95`) from backend config.
    public func updateCaptureQuality(maxEdge: Int, jpegQuality: Int) {
        let clampedEdge = max(640, min(3840, maxEdge))
        let clampedQ = CGFloat(max(30, min(95, jpegQuality))) / 100.0
        sequenceLock.lock()
        self.maxEdge = clampedEdge
        self.jpegQuality = clampedQ
        sequenceLock.unlock()
    }

    /// Update multi-monitor target (`"auto"` to follow mouse/active screen, or a specific display ID / 1-based index).
    public func updateDisplayTarget(_ target: String) {
        let cleaned = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextTarget = cleaned.isEmpty ? "auto" : cleaned
        guard nextTarget != displayTarget else { return }
        displayTarget = nextTarget
        if isCapturing {
            Task { await start(includeOwnWindows: includeOwnWindows) }
        }
    }

    public func resolveDesiredDisplayID() -> CGDirectDisplayID {
        let t = displayTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty || t == "auto" {
            return Self.preferredActiveDisplayID()
        }
        let descriptors = currentDisplays()
        if let idx = Int(t), idx >= 1, idx <= descriptors.count {
            return CGDirectDisplayID(descriptors[idx - 1].id)
        }
        if let explicitId = UInt32(t), descriptors.contains(where: { $0.id == Int(explicitId) }) {
            return CGDirectDisplayID(explicitId)
        }
        return Self.preferredActiveDisplayID()
    }

    private static func logicalBoundsArray(for displayId: CGDirectDisplayID) -> [Int] {
        let b = CGDisplayBounds(displayId)
        return [
            Int( b.origin.x.rounded() ),
            Int( b.origin.y.rounded() ),
            max(1, Int( b.size.width.rounded() )),
            max(1, Int( b.size.height.rounded() )),
        ]
    }

    public func currentDisplays() -> [DisplayDescriptor] {
        let screens = NSScreen.screens
        if screens.isEmpty {
            let b = CGDisplayBounds(CGMainDisplayID())
            return [DisplayDescriptor(id: Int(CGMainDisplayID()), width: Int(b.width), height: Int(b.height), scale: 2.0)]
        }
        return screens.map { screen in
            let num = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? Int(CGMainDisplayID())
            return DisplayDescriptor(
                id: num,
                width: Int(screen.frame.width),
                height: Int(screen.frame.height),
                scale: Double(screen.backingScaleFactor)
            )
        }
    }

    public static func preferredActiveDisplayID() -> CGDirectDisplayID {
        let screens = NSScreen.screens
        if !screens.isEmpty {
            let mouse = NSEvent.mouseLocation
            if let underMouse = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
               let num = (underMouse.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                return CGDirectDisplayID(num)
            }
            if let mainScreen = NSScreen.main,
               let num = (mainScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                return CGDirectDisplayID(num)
            }
        }
        return CGMainDisplayID()
    }

    public func start(includeOwnWindows: Bool = false) async {
        self.includeOwnWindows = includeOwnWindows
        await stop()

        let preferredId = await MainActor.run { self.resolveDesiredDisplayID() }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mainId = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == preferredId })
                ?? content.displays.first(where: { $0.displayID == mainId })
                ?? content.displays.first else {
                isCapturing = false
                onError?("No active display available for capture")
                return
            }
            let prevId = activeDisplayId
            activeDisplayId = display.displayID
            if display.displayID != prevId {
                let newId = display.displayID
                let callback = self.onActiveDisplayChanged
                DispatchQueue.main.async {
                    callback?(newId)
                }
            }

            let myPid = ProcessInfo.processInfo.processIdentifier
            let excludedApps: [SCRunningApplication] = includeOwnWindows
                ? []
                : content.applications.filter { $0.processID == myPid }

            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let cfg = SCStreamConfiguration()

            let (outW, outH) = Self.scaledDimensions(
                width: display.width,
                height: display.height,
                maxEdge: maxEdge
            )
            cfg.width = outW
            cfg.height = outH
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 8)
            cfg.queueDepth = 3
            cfg.showsCursor = true

            diffEstimator.reset()
            self.hasEmittedFirstFrame = false
            let scStream = SCStream(filter: filter, configuration: cfg, delegate: self)
            try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await scStream.startCapture()
            self.stream = scStream
            self.currentFilter = filter
            self.currentConfiguration = cfg
            self.isCapturing = true
            self.permissionDenied = false
        } catch {
            self.isCapturing = false
            let nsErr = error as NSError
            if nsErr.code == -3801 || !CGPreflightScreenCaptureAccess() {
                self.permissionDenied = true
            }
            onError?("Screen capture start failed: \(error.localizedDescription)")
        }
    }

    public func stop() async {
        isCapturing = false
        guard let existing = stream else { return }
        stream = nil
        currentFilter = nil
        currentConfiguration = nil
        try? await existing.stopCapture()
    }

    private func nextSequence() -> UInt32 {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        sequence &+= 1
        return sequence
    }

    /// Capture a single up-to-date screenshot on demand.
    ///
    /// The streaming path is throttled and change-gated (and may not emit at all while a frozen frame is
    /// static), which can leave post-action verification with a stale pre-action frame. This pull path
    /// always captures the current display so the runtime can confirm an action's real visual result.
    public func captureFreshFrame() async -> (Data, CapturedFrameMeta)? {
        let preferredId = await MainActor.run { self.resolveDesiredDisplayID() }
        if !isCapturing || preferredId != activeDisplayId {
            await start(includeOwnWindows: includeOwnWindows)
        }
        let image: CGImage
#if swift(>=5.9)
        if #available(macOS 14.0, *) {
            guard let filter = currentFilter, let cfg = currentConfiguration else { return nil }
            do {
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            } catch {
                onError?("On-demand screen capture failed: \(error.localizedDescription)")
                return nil
            }
        } else {
            // macOS 13 runtime on a newer toolchain: filtered ScreenCaptureKit fallback.
            guard let cgImage = await captureFilteredFreshImage() else {
                onError?("On-demand screen capture failed on display \(activeDisplayId)")
                return nil
            }
            image = cgImage
        }
#else
        // Swift < 5.9 / SDK < 14 has no SCScreenshotManager type at all.
        guard let cgImage = await captureFilteredFreshImage() else {
            onError?("On-demand screen capture failed on display \(activeDisplayId)")
            return nil
        }
        image = cgImage
#endif
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, let jpegData = Self.encodeJPEG(image, quality: jpegQuality) else { return nil }
        let seq = nextSequence()
        latestFrameSize = CGSize(width: w, height: h)
        let meta = CapturedFrameMeta(
            sequence: seq,
            displayId: Int(activeDisplayId),
            displayBounds: Self.logicalBoundsArray(for: activeDisplayId),
            width: w,
            height: h,
            changedRect: [0, 0, 0, 0],
            changeRatio: 0.0
        )
        return (jpegData, meta)
    }

    /// Filtered ScreenCaptureKit one-shot capture for toolchains/runtimes without
    /// `SCScreenshotManager` (macOS 13 / Swift 5.8). Uses the live stream's
    /// `SCContentFilter` and configured dimensions, so the app-window visibility
    /// opt-out (`includeOwnWindows`) and the streaming frame size budget are preserved.
    private func captureFilteredFreshImage() async -> CGImage? {
        guard let filter = currentFilter, let cfg = currentConfiguration else { return nil }
        let capture = OneShotFilteredFrameCapture()
        return await capture.capture(filter: filter, configuration: cfg)
    }

    public static func scaledDimensions(width: Int, height: Int, maxEdge: Int) -> (Int, Int) {
        guard width > 0, height > 0 else { return (1280, 800) }
        let longest = max(width, height)
        if longest <= maxEdge {
            return (width & ~1, height & ~1)
        }
        let ratio = Double(maxEdge) / Double(longest)
        let w = max(2, Int(round(Double(width) * ratio)) & ~1)
        let h = max(2, Int(round(Double(height) * ratio)) & ~1)
        return (w, h)
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        if displayTarget.lowercased() == "auto",
           !isSwitchingDisplay,
           (now - lastDisplayCheckTime) >= 1.2 {
            lastDisplayCheckTime = now
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCapturing, !self.isSwitchingDisplay, self.displayTarget.lowercased() == "auto" else { return }
                let desired = self.resolveDesiredDisplayID()
                if desired != self.activeDisplayId {
                    self.isSwitchingDisplay = true
                    Task { [weak self] in
                        guard let self else { return }
                        await self.start(includeOwnWindows: self.includeOwnWindows)
                        self.isSwitchingDisplay = false
                    }
                }
            }
        }
        if (now - lastEmitTime) < minIntervalSeconds { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let rect = ciImage.extent
        guard rect.width > 0, rect.height > 0,
              let cgImage = ciContext.createCGImage(ciImage, from: rect) else {
            return
        }

        let w = cgImage.width
        let h = cgImage.height
        let metrics = diffEstimator.changedMetrics(for: cgImage, frameWidth: w, frameHeight: h)

        // Always emit the first frame; afterwards emit on genuine visual change (>=0.4% tiles) or 2.0s heartbeat
        let isFirst = !hasEmittedFirstFrame
        let hasChange = metrics.ratio >= 0.004
        if !isFirst && !hasChange && (now - lastEmitTime) < 2.0 {
            return
        }

        guard let jpegData = Self.encodeJPEG(cgImage, quality: jpegQuality) else { return }
        lastEmitTime = now
        hasEmittedFirstFrame = true
        let seq = nextSequence()
        latestFrameSize = CGSize(width: w, height: h)

        let meta = CapturedFrameMeta(
            sequence: seq,
            displayId: Int(activeDisplayId),
            displayBounds: Self.logicalBoundsArray(for: activeDisplayId),
            width: w,
            height: h,
            changedRect: hasChange ? metrics.rect : [0, 0, 0, 0],
            changeRatio: hasChange ? metrics.ratio : 0.0
        )
        onFrame?(jpegData, meta)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?("Screen capture stopped: \(error.localizedDescription)")
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, opts)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

/// One-shot filtered ScreenCaptureKit frame grab used by `captureFreshFrame()`
/// where `SCScreenshotManager` is unavailable (macOS 13 / Swift 5.8).
private final class OneShotFilteredFrameCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var continuation: CheckedContinuation<CGImage?, Never>?
    private var stream: SCStream?
    private var timeoutWork: DispatchWorkItem?

    func capture(filter: SCContentFilter, configuration: SCStreamConfiguration) async -> CGImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            lock.lock()
            self.continuation = continuation
            lock.unlock()

            let cfg = SCStreamConfiguration()
            cfg.width = configuration.width
            cfg.height = configuration.height
            cfg.pixelFormat = configuration.pixelFormat
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 15)
            cfg.queueDepth = 1
            cfg.showsCursor = configuration.showsCursor

            do {
                let scStream = SCStream(filter: filter, configuration: cfg, delegate: self)
                let queue = DispatchQueue(label: "ai.miniskydive.freshframe", qos: .userInitiated)
                try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                lock.lock()
                stream = scStream
                lock.unlock()

                let work = DispatchWorkItem { [weak self] in self?.finish(nil) }
                lock.lock()
                timeoutWork = work
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.75, execute: work)

                scStream.startCapture(completionHandler: { [weak self] error in
                    if error != nil { self?.finish(nil) }
                })
            } catch {
                finish(nil)
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            finish(nil)
            return
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let rect = ciImage.extent
        guard rect.width > 0, rect.height > 0, let image = ciContext.createCGImage(ciImage, from: rect) else {
            finish(nil)
            return
        }
        finish(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        finish(nil)
    }

    private func finish(_ image: CGImage?) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let scStream = stream
        stream = nil
        let work = timeoutWork
        timeoutWork = nil
        lock.unlock()

        work?.cancel()
        if let scStream {
            scStream.stopCapture(completionHandler: nil)
        }
        cont?.resume(returning: image)
    }
}
