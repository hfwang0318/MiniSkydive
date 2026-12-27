import Speech
import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class LiveSpeechDiagnosticsTests: XCTestCase {

    // MARK: - contextualStrings 配置

    func testDefaultContextualStringsCoverAppsPaymentsAndProducts() {
        let words = LiveSpeechRecognizer.defaultContextualStrings
        for required in [
            "美团", "微信", "备忘录", "设置", "相机", "相册", "淘宝", "支付宝",
            "小红书", "抖音", "哔哩哔哩", "高德地图", "百度网盘", "腾讯会议",
            "支付", "付款", "极速支付", "立即支付", "确认支付", "去支付", "确认付款",
            "转账", "下单", "提交订单", "结算",
            "粑粑柑", "粑粑蛋", "宝宝柑", "购物车", "商品"
        ] {
            XCTAssertTrue(words.contains(required), "默认 contextualStrings 应包含：\(required)")
        }
        XCTAssertLessThanOrEqual(words.count, 100, "contextualStrings 数量适中")
        XCTAssertEqual(Set(words).count, words.count, "默认列表不应重复")
    }

    func testMergedContextualStringsAppendsExtraAndDeduplicates() {
        let merged = LiveSpeechRecognizer.mergedContextualStrings(
            base: ["美团", " 微信 ", "", "美团"],
            extra: ["微信", "粑粑柑", "  ", "扫呗"]
        )
        XCTAssertEqual(merged, ["美团", "微信", "粑粑柑", "扫呗"])
    }

    func testRecognizerExposesContextualStringsAndUpdateExtendsDefaults() {
        let recognizer = LiveSpeechRecognizer()
        XCTAssertTrue(recognizer.contextualStrings.contains("美团"))
        XCTAssertTrue(recognizer.contextualStrings.contains("极速支付"))
        XCTAssertTrue(recognizer.contextualStrings.contains("粑粑柑"))

        recognizer.updateContextualStrings(["自定义商品名", "美团"])
        XCTAssertTrue(recognizer.contextualStrings.contains("自定义商品名"))
        XCTAssertEqual(recognizer.contextualStrings.filter { $0 == "美团" }.count, 1, "重复词应去重")

        let custom = LiveSpeechRecognizer(contextualStrings: ["仅自定义"])
        XCTAssertEqual(custom.contextualStrings, ["仅自定义"])
        // 协议默认实现：测试替身无需实现新属性/方法
        let fake = FakeLiveSpeechRecognizer()
        XCTAssertNil(fake.lastPartialConfidence)
        XCTAssertNil(fake.lastFinalConfidence)
        XCTAssertEqual(fake.contextualStrings, [])
        fake.updateContextualStrings(["x"])
    }

    func testRecognitionRequestReceivesContextualStringsAndOnDeviceFlag() throws {
        let locale = Locale(identifier: "zh-CN")
        guard let speechRecognizer = SFSpeechRecognizer(locale: locale) else {
            throw XCTSkip("当前模拟器环境无法创建 zh-CN SFSpeechRecognizer")
        }
        let strings = LiveSpeechRecognizer.mergedContextualStrings(extra: ["粑粑柑"])
        let request = LiveSpeechRecognizer.makeRecognitionRequest(
            recognizer: speechRecognizer,
            contextualStrings: strings
        )
        XCTAssertEqual(request.contextualStrings, strings, "contextualStrings 应进入识别请求")
        XCTAssertTrue(request.shouldReportPartialResults)
        XCTAssertEqual(request.taskHint, .dictation)
        XCTAssertEqual(request.requiresOnDeviceRecognition, speechRecognizer.supportsOnDeviceRecognition)
    }

    // MARK: - 置信度聚合与诊断事件

    func testAggregateConfidenceComputesMinAverageAndCount() {
        let aggregated = SpeechDiagnosticTracker.aggregate([0.9, 0.5, 0.7])
        XCTAssertEqual(aggregated?.min ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(aggregated?.average ?? -1, 0.7, accuracy: 0.0001)
        XCTAssertEqual(aggregated?.segmentCount, 3)

        XCTAssertNil(SpeechDiagnosticTracker.aggregate([]), "系统不提供分段置信度时为 nil")
        XCTAssertNil(SpeechDiagnosticTracker.aggregate([.nan]))

        let single = SpeechDiagnosticTracker.aggregate([0.4])
        XCTAssertEqual(single?.min ?? -1, 0.4, accuracy: 0.0001)
        XCTAssertEqual(single?.average ?? -1, 0.4, accuracy: 0.0001)
        XCTAssertEqual(single?.segmentCount, 1)
    }

    func testTextSummaryHonorsPrivacyPolicy() {
        let text = "打开美图秀秀然后搜索粑粑柑"
        XCTAssertEqual(SpeechDiagnosticTracker.summarize(text, privacy: .full), text)
        XCTAssertEqual(SpeechDiagnosticTracker.summarize(text, privacy: .prefix(4)), "打开美图…")
        XCTAssertEqual(SpeechDiagnosticTracker.summarize("打开", privacy: .prefix(4)), "打开")
        XCTAssertEqual(SpeechDiagnosticTracker.summarize(text, privacy: .characterCountOnly), "[\(text.count) chars]")
    }

    func testDiagnosticTrackerEmitsPartialAndFinalWithTimingConfidenceAndSource() {
        var tracker = SpeechDiagnosticTracker(
            privacy: .prefix(6),
            silenceTimeout: 1.5,
            finalizeGrace: 0.9,
            source: SpeechDiagnosticTracker.sourceName(requiresOnDeviceRecognition: true),
            requiresOnDeviceRecognition: true
        )
        let start = Date(timeIntervalSince1970: 1000)
        tracker.beginUtterance(at: start, generation: 7)

        let partial = tracker.recordPartial(
            text: "打开美图秀秀然后搜索粑粑柑",
            confidences: [0.9, 0.5, 0.7],
            at: start.addingTimeInterval(0.5),
            generation: 7
        )
        XCTAssertEqual(partial.kind, .partial)
        XCTAssertFalse(partial.isFinal)
        XCTAssertEqual(partial.textSummary, "打开美图秀秀…")
        XCTAssertEqual(partial.textCharacterCount, "打开美图秀秀然后搜索粑粑柑".count)
        XCTAssertEqual(partial.utteranceMs ?? -1, 500, accuracy: 0.001)
        XCTAssertEqual(partial.sincePreviousEventMs ?? -1, 500, accuracy: 0.001)
        XCTAssertEqual(partial.confidence?.min ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(partial.confidence?.average ?? -1, 0.7, accuracy: 0.0001)
        XCTAssertEqual(partial.confidence?.segmentCount, 3)
        XCTAssertEqual(partial.source, "system-on-device")
        XCTAssertTrue(partial.requiresOnDeviceRecognition)
        XCTAssertEqual(partial.silenceTimeoutMs, 1500, accuracy: 0.001)
        XCTAssertEqual(partial.finalizeGraceMs, 900, accuracy: 0.001)
        XCTAssertEqual(partial.generation, 7)
        XCTAssertEqual(tracker.lastPartialConfidence?.average ?? -1, 0.7, accuracy: 0.0001)

        let final = tracker.recordFinal(
            text: "打开美图秀秀",
            confidences: [0.8, 0.6],
            at: start.addingTimeInterval(1.4),
            generation: 7,
            trigger: "silenceTimeout"
        )
        XCTAssertEqual(final.kind, .final)
        XCTAssertTrue(final.isFinal)
        XCTAssertEqual(final.textSummary, "打开美图秀秀")
        XCTAssertEqual(final.utteranceMs ?? -1, 1400, accuracy: 0.001)
        XCTAssertEqual(final.sincePreviousEventMs ?? -1, 900, accuracy: 0.001)
        XCTAssertEqual(final.confidence?.average ?? -1, 0.7, accuracy: 0.0001)
        XCTAssertEqual(final.trigger, "silenceTimeout")
        XCTAssertEqual(tracker.lastFinalConfidence?.min ?? -1, 0.6, accuracy: 0.0001)
    }

    func testDiagnosticTrackerFinalFallsBackToLastPartialConfidenceWhenSegmentsMissing() {
        var tracker = SpeechDiagnosticTracker(privacy: .characterCountOnly)
        let start = Date(timeIntervalSince1970: 2000)
        tracker.beginUtterance(at: start, generation: 1)

        let partial = tracker.recordPartial(text: "好", confidences: [0.55], at: start.addingTimeInterval(0.3), generation: 1)
        XCTAssertEqual(partial.confidence?.average ?? -1, 0.55, accuracy: 0.0001)

        // 宽限兜底收尾没有新的分段置信度：沿用本句最后一次 partial 的置信度
        let final = tracker.recordFinal(text: "好", confidences: [], at: start.addingTimeInterval(1.2), generation: 1, trigger: "finalizeGrace")
        XCTAssertEqual(final.confidence?.average ?? -1, 0.55, accuracy: 0.0001)
        XCTAssertEqual(final.textSummary, "[1 chars]")
        XCTAssertEqual(tracker.lastFinalConfidence?.average ?? -1, 0.55, accuracy: 0.0001)

        // 新一句开始时清空 partial 置信度；完全没有置信度时 final 为 nil
        tracker.beginUtterance(at: start.addingTimeInterval(2), generation: 2)
        XCTAssertNil(tracker.lastPartialConfidence)
        let plainFinal = tracker.recordFinal(text: "打开微信", confidences: [], at: start.addingTimeInterval(2.4), generation: 2, trigger: "systemFinal")
        XCTAssertNil(plainFinal.confidence)
        XCTAssertEqual(plainFinal.sincePreviousEventMs ?? -1, 400, accuracy: 0.001)
        XCTAssertEqual(plainFinal.generation, 2)
    }

    func testDiagnosticHookReceivesEventsAndLogMessageOmitsPrivateTextFromMetadata() {
        var captured: [SpeechDiagnosticEvent] = []
        var tracker = SpeechDiagnosticTracker(privacy: .prefix(3))
        let start = Date(timeIntervalSince1970: 3000)
        tracker.beginUtterance(at: start, generation: 0)
        captured.append(tracker.recordPartial(text: "打开美团", confidences: [0.8], at: start.addingTimeInterval(0.2), generation: 0))
        let marker = tracker.marker(kind: .silenceTimeout, at: start.addingTimeInterval(1.7), generation: 0, trigger: "silenceTimeout")
        captured.append(marker)
        captured.append(tracker.recordFinal(text: "打开美团", confidences: [0.8], at: start.addingTimeInterval(2.6), generation: 0, trigger: "finalizeGrace"))

        XCTAssertEqual(captured.map(\.kind), [.partial, .silenceTimeout, .final])
        XCTAssertEqual(captured[0].textSummary, "打开美…")
        XCTAssertTrue(captured[1].logMetadata.contains("silenceTimeout"))
        XCTAssertFalse(captured[1].logMetadata.contains("打开美"), "元数据日志不含文本内容（文本仅通过 private 字段记录）")
        XCTAssertTrue(captured[1].logMetadata.contains("source=system-on-device"))
        XCTAssertTrue(captured[2].logMessage.contains("text=\"打开美…\""))
        XCTAssertEqual(captured[2].trigger, "finalizeGrace")
    }

    func testRecognizerInjectableDiagnosticHookAndConfidenceExposure() {
        var captured: [SpeechDiagnosticEvent] = []
        let recognizer = LiveSpeechRecognizer(
            textLogPrivacy: .prefix(4),
            diagnosticHandler: { captured.append($0) }
        )
        let t0 = Date(timeIntervalSince1970: 4000)

        let partial = recognizer.recordRecognitionDiagnostic(
            text: "打开美图秀秀",
            isFinal: false,
            segmentConfidences: [0.9, 0.5],
            at: t0
        )
        XCTAssertEqual(partial.kind, .partial)
        XCTAssertEqual(partial.textSummary, "打开美图…")
        XCTAssertEqual(partial.confidence?.min ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(recognizer.lastPartialConfidence ?? -1, 0.7, accuracy: 0.0001, "partial 置信度应暴露给上层")
        XCTAssertNil(recognizer.lastFinalConfidence)

        let final = recognizer.recordRecognitionDiagnostic(
            text: "打开美图秀秀",
            isFinal: true,
            segmentConfidences: [0.6],
            at: t0.addingTimeInterval(0.8)
        )
        XCTAssertEqual(final.kind, .final)
        XCTAssertTrue(final.isFinal)
        XCTAssertEqual(final.textSummary, "打开美图…")
        XCTAssertEqual(recognizer.lastFinalConfidence ?? -1, 0.6, accuracy: 0.0001, "final 置信度应暴露给上层")
        XCTAssertEqual(captured.map(\.kind), [.partial, .final], "注入的日志钩子应被调用")
        XCTAssertEqual(captured.map(\.textSummary), ["打开美图…", "打开美图…"])
        XCTAssertTrue(captured.allSatisfy { $0.textCharacterCount == 6 && $0.source.hasPrefix("system-") })
        XCTAssertEqual(captured[1].sincePreviousEventMs ?? -1, 800, accuracy: 0.001)
    }
}
