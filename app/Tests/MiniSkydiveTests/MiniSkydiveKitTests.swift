import CoreGraphics
import Foundation
import Testing
@testable import MiniSkydiveKit

@Suite("MiniSkydiveKit Clean-Room Tests")
struct MiniSkydiveKitTests {

    @Test("MediaPacketCodec encodes and decodes big-endian >BdI headers accurately")
    func mediaPacketRoundTrip() {
        let payload = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let encoded = MediaPacketCodec.encode(channel: .jpegFrame, timestamp: 12.345, sequence: 42, payload: payload)
        #expect(encoded.count == 13 + payload.count)

        let decoded = MediaPacketCodec.decodeHeader(encoded)
        #expect(decoded != nil)
        #expect(decoded?.channel == MediaChannel.jpegFrame.rawValue)
        #expect(abs((decoded?.timestamp ?? 0) - 12.345) < 1e-6)
        #expect(decoded?.sequence == 42)
        #expect(encoded.subdata(in: 13..<encoded.count) == payload)
    }

    @Test("BrainLauncher prefers embedded DMG Python, then legacy bootstrap, then brain.json, then ancestor venv")
    func brainLauncherResolutionOrder() {
        let allInOne = BrainLauncher.resolvePlan(
            bundlePath: "/Applications/MiniSkydive.app",
            supportDir: "/Users/test/Library/Application Support/Skydive-Agent",
            installRecord: nil,
            fileExists: { path in
                path == "/Applications/MiniSkydive.app/Contents/Resources/backend/config.toml"
                    || path == "/Applications/MiniSkydive.app/Contents/Resources/backend/python/bin/python3"
            }
        )
        #expect(allInOne?.pythonExecutable == "/Applications/MiniSkydive.app/Contents/Resources/backend/python/bin/python3")
        #expect(allInOne?.workingDirectory == "/Users/test/Library/Application Support/Skydive-Agent")
        #expect(allInOne?.bootstrapScript == nil)

        let embedded = BrainLauncher.resolvePlan(
            bundlePath: "/Applications/MiniSkydive.app",
            supportDir: "/Users/test/Library/Application Support/Skydive-Agent",
            installRecord: nil,
            fileExists: { path in
                path == "/Applications/MiniSkydive.app/Contents/Resources/backend/config.toml"
                    || path == "/Applications/MiniSkydive.app/Contents/Resources/backend/setup_runtime.sh"
            }
        )
        #expect(embedded?.pythonExecutable == "/Users/test/Library/Application Support/Skydive-Agent/venv/bin/python")
        #expect(embedded?.workingDirectory == "/Users/test/Library/Application Support/Skydive-Agent")
        #expect(embedded?.bootstrapScript == "/Applications/MiniSkydive.app/Contents/Resources/backend/setup_runtime.sh")

        let record = BrainLauncher.InstallRecord(python: "/repo/.venv/bin/python", root: "/repo")
        let fromRecord = BrainLauncher.resolvePlan(
            bundlePath: "/tmp/Other.app",
            supportDir: "/tmp/support",
            installRecord: record,
            fileExists: { path in
                path == "/repo/.venv/bin/python" || path == "/repo/config.toml"
            }
        )
        #expect(fromRecord?.pythonExecutable == "/repo/.venv/bin/python")
        #expect(fromRecord?.configPath == "/repo/config.toml")
        #expect(fromRecord?.bootstrapScript == nil)
    }

    @Test("QuartzActionExecutor parses all supported wire commands and maps Retina coordinates")
    func wireCommandParsingAndMapping() {
        #expect(QuartzActionExecutor.parse(line: "click 735 478") == .click(x: 735, y: 478, button: "left", clicks: 1))
        #expect(QuartzActionExecutor.parse(line: "click 100 200 right") == .click(x: 100, y: 200, button: "right", clicks: 1))
        #expect(QuartzActionExecutor.parse(line: "double 320 180") == .click(x: 320, y: 180, button: "left", clicks: 2))
        #expect(QuartzActionExecutor.parse(line: "drag 10 20 300 400") == .drag(x1: 10, y1: 20, x2: 300, y2: 400))
        #expect(QuartzActionExecutor.parse(line: "scroll 500 500 0 -120") == .scroll(x: 500, y: 500, dx: 0, dy: -120))
        #expect(QuartzActionExecutor.parse(line: "type \"你好 MiniSkydive\"") == .typeText("你好 MiniSkydive"))
        #expect(QuartzActionExecutor.parse(line: "press cmd+shift+p") == .press(keys: ["cmd", "shift", "p"]))
        #expect(QuartzActionExecutor.parse(line: "wait 450") == .wait(milliseconds: 450))
        #expect(QuartzActionExecutor.parse(line: "done \"all set\"") == .done("all set"))

        let pt = QuartzActionExecutor.mapToDisplayPoint(
            x: 1470, y: 956,
            frameSize: CGSize(width: 2940, height: 1912),
            displayBounds: CGRect(x: 0, y: 0, width: 1470, height: 956)
        )
        #expect(abs(pt.x - 735.0) < 0.01)
        #expect(abs(pt.y - 478.0) < 0.01)
    }

    @Test("Command results carry the actual landing point and normalized frame coordinates")
    func actualLandingPointAndResultPayload() {
        let bounds = CGRect(x: -100, y: 50, width: 1470, height: 956)
        let displayed = QuartzActionExecutor.mapToDisplayPoint(
            x: 735, y: 478,
            frameSize: CGSize(width: 1470, height: 956),
            displayBounds: bounds
        )
        #expect(abs(displayed.x - 635.0) < 0.01)
        #expect(abs(displayed.y - 528.0) < 0.01)

        let norm = QuartzActionExecutor.normalizedFramePoint(displayed, displayBounds: bounds)
        #expect(norm != nil)
        #expect(abs((norm?.x ?? -1) - 0.5) < 0.001)
        #expect(abs((norm?.y ?? -1) - 0.5) < 0.001)

        let clamped = QuartzActionExecutor.normalizedFramePoint(
            CGPoint(x: -500, y: 5000), displayBounds: bounds
        )
        #expect(clamped == CGPoint(x: 0, y: 1))
        #expect(QuartzActionExecutor.normalizedFramePoint(displayed, displayBounds: .zero) == nil)

        // A downscaled capture frame (1280x828) must map back to the same normalized point in a
        // different logical display size (1470x956); the runtime scales nx/ny onto the screenshot.
        let retinaBounds = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let scaledPoint = QuartzActionExecutor.mapToDisplayPoint(
            x: 640, y: 414,
            frameSize: CGSize(width: 1280, height: 828),
            displayBounds: retinaBounds
        )
        let scaledNorm = QuartzActionExecutor.normalizedFramePoint(scaledPoint, displayBounds: retinaBounds)
        #expect(scaledNorm != nil)
        #expect(abs((scaledNorm?.x ?? -1) - 0.5) < 0.001)
        #expect(abs((scaledNorm?.y ?? -1) - 0.5) < 0.001)

        let outcome = CommandOutcome(
            cmdId: "c1",
            ok: true,
            actualPoint: displayed,
            actualNormalized: norm,
            actualDisplayId: 7
        )
        let entry = SkydiveSessionClient.commandResultEntry(for: outcome)
        #expect(entry["cmd_id"] as? String == "c1")
        #expect(entry["ok"] as? Bool == true)
        let actual = entry["actual_point"] as? [String: Any]
        #expect(actual != nil)
        #expect(abs(((actual?["x"] as? Double) ?? -1) - 635.0) < 0.01)
        #expect(abs(((actual?["y"] as? Double) ?? -1) - 528.0) < 0.01)
        #expect(abs(((actual?["nx"] as? Double) ?? -1) - 0.5) < 0.001)
        #expect(abs(((actual?["ny"] as? Double) ?? -1) - 0.5) < 0.001)
        #expect(actual?["display"] as? Int == 7)

        let plain = SkydiveSessionClient.commandResultEntry(for: CommandOutcome(cmdId: "c2", ok: true))
        #expect(plain["actual_point"] == nil)
    }

    @Test("FrameDiffEstimator detects localized visual change bounding rect")
    func frameDiffRectDetection() {
        let gridW = 16
        let gridH = 10
        let prev = [UInt8](repeating: 40, count: gridW * gridH)
        var curr = prev
        // Mutate a localized patch at (x=4..6, y=2..3)
        for y in 2...3 {
            for x in 4...6 {
                curr[y * gridW + x] = 200
            }
        }
        let rect = FrameDiffEstimator.computeChangedRect(
            previous: prev,
            current: curr,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000
        )
        #expect(rect == [400, 200, 300, 200])

        let identical = FrameDiffEstimator.computeChangedRect(
            previous: prev,
            current: prev,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000
        )
        #expect(identical == [0, 0, 0, 0])

        // Two tiny distant corner pixels must produce a tiny true changeRatio (< 2%), NOT a 90% bounding box
        var twoCorners = prev
        twoCorners[1 * gridW + 0] = 220
        twoCorners[(gridH - 1) * gridW + (gridW - 1)] = 220
        let cornerMetrics = FrameDiffEstimator.computeChangedMetrics(
            previous: prev,
            current: twoCorners,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000,
            skipMenuBarRow: true
        )
        #expect(cornerMetrics.ratio > 0.0)
        #expect(cornerMetrics.ratio < 0.02)

        // Menu-bar row 0 and bottom-center Floating Bar zone must produce 0.0 ratio
        var hudOnly = prev
        hudOnly[0 * gridW + 14] = 250 // menu bar clock / ClashX speed
        hudOnly[(gridH - 1) * gridW + (gridW / 2)] = 250 // floating bar center
        let hudMetrics = FrameDiffEstimator.computeChangedMetrics(
            previous: prev,
            current: hudOnly,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000,
            skipMenuBarRow: true
        )
        #expect(hudMetrics.ratio == 0.0)
    }

    @Test("InkDrawInstruction parses extended colors and projects Retina norm_points accurately")
    func inkParsingAndProjection() {
        let raw: [String: Any] = [
            "shape": "pen",
            "color": "emerald",
            "ttl_ms": 9000,
            "params": [
                "points": [[735, 478], [1470, 956]],
                "norm_points": [[0.25, 0.5], [0.75, 0.5]],
                "frame_w": 2940,
                "frame_h": 1912,
                "width": 5.5,
            ],
        ]
        let inst = SkydiveSessionClient.parseInkInstruction(from: raw)
        #expect(inst != nil)
        #expect(inst?.shape == "pen")
        #expect(inst?.color == "emerald")
        #expect(inst?.ttlMs == 9000)

        let projected = OverlayController.projectPoints(
            instruction: inst!,
            displaySize: CGSize(width: 1470, height: 956)
        )
        #expect(projected.count == 2)
        #expect(abs(projected[0].x - 367.5) < 0.01)
        #expect(abs(projected[0].y - 478.0) < 0.01)
        #expect(abs(projected[1].x - 1102.5) < 0.01)
        #expect(abs(projected[1].y - 478.0) < 0.01)
    }

    @Test("Backend disconnect closes active tasks and reports whether anything was stopped")
    func disconnectStopsActiveTasks() {
        var tasks = [
            TaskRecord(id: "1", title: "Active run", state: "active"),
            TaskRecord(id: "2", title: "Finished run", state: "done"),
        ]
        #expect(TaskRecovery.stopActiveTasksAfterDisconnect(&tasks) == true)
        #expect(tasks[0].state == "stopped")
        #expect(tasks[0].isActive == false)
        #expect(tasks[1].state == "done")
        #expect(TaskRecovery.stopActiveTasksAfterDisconnect(&tasks) == false)
    }

    @Test("InkPalette resolves ink, coral, brown, and hex colors accurately without sky fallback")
    func inkPaletteColors() {
        let ink = InkPalette.color("ink").usingColorSpace(.sRGB)!
        #expect(ink.redComponent < 0.15 && ink.greenComponent < 0.20 && ink.blueComponent < 0.30)

        let coral = InkPalette.color("coral").usingColorSpace(.sRGB)!
        #expect(coral.redComponent > 0.90 && coral.greenComponent < 0.50 && coral.blueComponent < 0.45)

        let sky = InkPalette.color("sky").usingColorSpace(.sRGB)!
        #expect(abs(ink.blueComponent - sky.blueComponent) > 0.5)

        let hex = InkPalette.color("#123456").usingColorSpace(.sRGB)!
        #expect(abs(hex.redComponent - (0x12 / 255.0)) < 0.01)
        #expect(abs(hex.greenComponent - (0x34 / 255.0)) < 0.01)
        #expect(abs(hex.blueComponent - (0x56 / 255.0)) < 0.01)
    }

    @Test("MicCaptureEngine skips AVAudioEngine cleanly without crashing when no default input device exists (Issue #27)")
    func micCaptureSkipsWithoutDefaultInputDevice() {
        let engine = MicCaptureEngine(defaultInputDeviceAvailable: { false })
        var receivedError: String?
        engine.onError = { msg in
            receivedError = msg
        }

        engine.start()

        #expect(engine.isRunning == false)
        #expect(engine.voiceProcessingActive == false)
        #expect(receivedError?.contains("No default microphone input device") == true)

        // Calling stop() after skipped start must also remain a safe no-op
        engine.stop()
        #expect(engine.isRunning == false)
    }

    @Test("Collapsed companion status maps connection, voice and agent phases to label, icon and tone")
    func companionStatusResolution() {
        func status(
            connection: ConnectionStatus = .connected,
            speaking: Bool = false,
            live: Bool = true,
            phase: AgentPhase = .listening,
            label: String = "Listening",
            activeTask: Bool = false
        ) -> FloatingCompanionStatus {
            FloatingCompanionStatus.resolve(
                connection: connection,
                isSpeaking: speaking,
                liveEnabled: live,
                phase: phase,
                phaseLabel: label,
                hasActiveTask: activeTask
            )
        }

        let offline = status(connection: .offline)
        #expect(offline.label == "OFFLINE")
        #expect(offline.tone == .neutral)
        #expect(offline.symbolName.isEmpty == false)

        #expect(status(connection: .connecting).label == "SYNC")
        #expect(status(connection: .connecting).tone == .amber)
        #expect(status(connection: .unreachable).label == "RETRY")
        #expect(status(connection: .unreachable).tone == .rose)

        let hearing = status(speaking: true, phase: .listening, label: "Listening")
        #expect(hearing.label == "HEARING")
        #expect(hearing.tone == .sky)
        #expect(hearing.busy == false)

        let paused = status(live: false, phase: .idle, label: "Idle")
        #expect(paused.label == "PAUSED")
        #expect(paused.tone == .amber)
        #expect(paused.busy == false)

        let planning = status(phase: .working, label: "Planning")
        #expect(planning.label == "PLANNING")
        #expect(planning.tone == .indigo)
        #expect(planning.busy)

        let thinking = status(phase: .working, label: "Thinking")
        #expect(thinking.label == "THINKING")
        #expect(thinking.tone == .indigo)
        #expect(thinking.busy)

        let search = status(phase: .working, label: "Search")
        #expect(search.label == "SEARCH")
        #expect(search.tone == .sky)
        #expect(search.busy)

        let tool = status(phase: .working, label: "Tool")
        #expect(tool.label == "TOOL")
        #expect(tool.tone == .amber)
        #expect(tool.busy)

        let action = status(phase: .working, label: "Action")
        #expect(action.label == "ACTION")
        #expect(action.tone == .sky)
        #expect(action.busy)

        let busyFallback = status(phase: .idle, label: "", activeTask: true)
        #expect(busyFallback.label == "ACTION")
        #expect(busyFallback.tone == .sky)
        #expect(busyFallback.busy)

        let listening = status(phase: .listening, label: "Listening")
        #expect(listening.label == "LISTENING")
        #expect(listening.tone == .emerald)
        #expect(listening.busy == false)

        let live = status(phase: .idle, label: "Idle")
        #expect(live.label == "LIVE")
        #expect(live.tone == .emerald)
        #expect(live.busy == false)
    }

    @Test("Companion panel frame keeps bottom edge and center anchored across capsule/bar sizes")
    func companionPanelFrameAnchoring() {
        let expanded = CGRect(x: 100, y: 40, width: FloatingCompanionLayout.expandedWidth, height: 82)

        let collapsed = FloatingCompanionLayout.panelFrame(
            current: expanded,
            contentSize: CGSize(width: FloatingCompanionLayout.collapsedWidth, height: FloatingCompanionLayout.collapsedHeight)
        )
        #expect(collapsed.width == FloatingCompanionLayout.collapsedWidth)
        #expect(collapsed.height == FloatingCompanionLayout.collapsedHeight)
        #expect(collapsed.midX == expanded.midX)
        #expect(collapsed.minY == expanded.minY)

        let reexpanded = FloatingCompanionLayout.panelFrame(
            current: collapsed,
            contentSize: CGSize(width: FloatingCompanionLayout.expandedWidth, height: 82.2)
        )
        #expect(reexpanded.width == FloatingCompanionLayout.expandedWidth)
        #expect(reexpanded.height == 83)
        #expect(reexpanded.midX == collapsed.midX)
        #expect(reexpanded.minY == collapsed.minY)

        let clamped = FloatingCompanionLayout.panelFrame(
            current: restrictedFrame,
            contentSize: CGSize(width: 900, height: 900)
        )
        #expect(clamped.width == FloatingCompanionLayout.expandedWidth)
        #expect(clamped.height == FloatingCompanionLayout.maxPanelHeight)
        #expect(clamped.midX == restrictedFrame.midX)

        let tiny = FloatingCompanionLayout.panelSize(forContentSize: CGSize(width: 10, height: 10))
        #expect(tiny.width == FloatingCompanionLayout.minPanelWidth)
        #expect(tiny.height == FloatingCompanionLayout.minPanelHeight)
    }

    @Test("Display re-anchor keeps the panel bottom-centered, preserves drag offset and clamps on screen")
    func companionPanelAnchorAfterDisplayChange() {
        let builtIn = CGRect(x: 0, y: 0, width: 1710, height: 1073)
        let collapsed = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: builtIn,
            contentSize: CGSize(width: FloatingCompanionLayout.collapsedWidth,
                                height: FloatingCompanionLayout.collapsedHeight)
        )
        #expect(collapsed.width == FloatingCompanionLayout.collapsedWidth)
        #expect(collapsed.height == FloatingCompanionLayout.collapsedHeight)
        #expect(collapsed.midX == builtIn.midX)
        #expect(collapsed.minY == builtIn.minY + FloatingCompanionLayout.defaultBottomMargin)

        // A different display arrangement after lid close/open re-centers the panel on it.
        let external = CGRect(x: 1710, y: -333, width: 2560, height: 1410)
        let reanchored = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: external,
            contentSize: CGSize(width: FloatingCompanionLayout.expandedWidth,
                                height: FloatingCompanionLayout.expandedBarHeight
                                    + FloatingCompanionLayout.expandedBottomInset
                                    + FloatingCompanionLayout.collapsedBottomInset)
        )
        #expect(reanchored.width == FloatingCompanionLayout.expandedWidth)
        #expect(reanchored.midX == external.midX)
        #expect(reanchored.minY == external.minY + FloatingCompanionLayout.defaultBottomMargin)

        // A user drag offset survives the re-anchor.
        let shifted = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: builtIn,
            contentSize: CGSize(width: FloatingCompanionLayout.collapsedWidth,
                                height: FloatingCompanionLayout.collapsedHeight),
            offset: CGPoint(x: 120, y: 40)
        )
        #expect(shifted.midX == builtIn.midX + 120)
        #expect(shifted.minY == builtIn.minY + FloatingCompanionLayout.defaultBottomMargin + 40)

        // Offsets that would push the panel off screen are clamped to the visible frame.
        let clamped = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: builtIn,
            contentSize: CGSize(width: FloatingCompanionLayout.expandedWidth, height: 82),
            offset: CGPoint(x: 5000, y: 5000)
        )
        #expect(clamped.maxX <= builtIn.maxX)
        #expect(clamped.maxY <= builtIn.maxY)
        let clampedLeft = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: builtIn,
            contentSize: CGSize(width: FloatingCompanionLayout.expandedWidth, height: 82),
            offset: CGPoint(x: -5000, y: -5000)
        )
        #expect(clampedLeft.minX >= builtIn.minX)
        #expect(clampedLeft.minY >= builtIn.minY)
    }

    private var restrictedFrame: CGRect {
        CGRect(x: 0, y: 0, width: 200, height: 100)
    }
}
