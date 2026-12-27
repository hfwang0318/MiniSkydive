import XCTest
@testable import MiniSkydiveIOS

/// 历史数据模型：旧 JSON 兼容、新审计字段往返、JSONValue、轮次指标映射与配置快照。
final class TaskHistoryAuditTests: XCTestCase {

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// 旧版 `history.json` 格式（2026-12-27 真机导出字段子集，无 turns/auditEvents/configSnapshot 及截图新字段）。
    private var legacyJSON: String {
        """
        [
          {
            "id": "D57B6566-1644-4076-ABFA-F5B5E883678F",
            "goal": "好，去街上",
            "startedAt": 1798380074.269902,
            "endedAt": 1798380085.301672,
            "outcome": {"completed": {"summary": "完成"}},
            "finalMessage": "完成",
            "steps": [
              {
                "id": "4C0664A0-FB07-4B3C-AA22-ADA18DA38CC8",
                "step": 0,
                "kind": "user",
                "text": "好，去街上",
                "timestamp": 1798380074.278136
              },
              {
                "id": "1CB6C0B0-26A2-43D4-9407-B700A852C876",
                "step": 0,
                "kind": "model",
                "text": "click 676 1605",
                "timestamp": 1798380077.5849218
              }
            ],
            "screenshots": [
              {
                "sequence": 14,
                "pixelWidth": 804,
                "pixelHeight": 1748,
                "capturedAt": 1798380074.585494,
                "reference": "screenshots/D57B6566-1644-4076-ABFA-F5B5E883678F/14-db5bf11d.jpg"
              }
            ]
          },
          {
            "id": "A6C1F0C0-0000-4000-8000-000000000001",
            "goal": "在美团买点宝宝蛋",
            "startedAt": 1798383600.0,
            "endedAt": 1798383600.1,
            "outcome": {"failed": {"message": "连接被拒绝"}},
            "finalMessage": "连接被拒绝",
            "steps": [],
            "screenshots": []
          },
          {
            "id": "2279B274-0000-4000-8000-000000000002",
            "goal": "普通",
            "startedAt": 1798378500.0,
            "outcome": {"running": {}},
            "finalMessage": "",
            "steps": [],
            "screenshots": []
          }
        ]
        """
    }

    // MARK: - 旧 JSON 兼容

    func testLegacyHistoryJSONDecodesWithNewFieldsNilAndRoundTrips() throws {
        let data = Data(legacyJSON.utf8)
        let records = try makeDecoder().decode([TaskHistoryRecord].self, from: data)
        XCTAssertEqual(records.count, 3)

        let first = records[0]
        XCTAssertEqual(first.id.uuidString, "D57B6566-1644-4076-ABFA-F5B5E883678F")
        XCTAssertEqual(first.goal, "好，去街上")
        XCTAssertEqual(first.outcome, .completed(summary: "完成"))
        XCTAssertEqual(first.finalMessage, "完成")
        XCTAssertEqual(first.steps.count, 2)
        XCTAssertEqual(first.steps.first?.kind, .user)
        XCTAssertNil(first.turns)
        XCTAssertNil(first.auditEvents)
        XCTAssertNil(first.configSnapshot)
        XCTAssertEqual(first.screenshots.count, 1)

        let shot = try XCTUnwrap(first.screenshots.first)
        XCTAssertEqual(shot.sequence, 14)
        XCTAssertEqual(shot.pixelWidth, 804)
        XCTAssertEqual(shot.pixelHeight, 1748)
        XCTAssertEqual(shot.reference, "screenshots/D57B6566-1644-4076-ABFA-F5B5E883678F/14-db5bf11d.jpg")
        XCTAssertNil(shot.originalPixelWidth)
        XCTAssertNil(shot.originalPixelHeight)
        XCTAssertNil(shot.storedPixelWidth)
        XCTAssertNil(shot.storedPixelHeight)
        XCTAssertNil(shot.role)
        XCTAssertNil(shot.originalReference)
        XCTAssertFalse(shot.isVerification, "旧记录 role 为 nil 时按决策帧处理")
        XCTAssertEqual(shot.resolvedOriginalPixelWidth, 804)
        XCTAssertEqual(shot.resolvedOriginalPixelHeight, 1748)

        XCTAssertEqual(records[1].outcome, .failed(message: "连接被拒绝"))
        XCTAssertEqual(records[1].endedAt?.timeIntervalSince1970 ?? 0, 1798383600.1, accuracy: 0.001)
        XCTAssertEqual(records[2].outcome, .running)
        XCTAssertTrue(records[2].isRunning)
        XCTAssertNil(records[2].endedAt)

        // 重新编码后可再次解码且语义一致
        let encoded = try makeEncoder().encode(records)
        let decoded = try makeDecoder().decode([TaskHistoryRecord].self, from: encoded)
        XCTAssertEqual(decoded, records)
        let jsonText = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(jsonText.contains("\"turns\""), "nil 新字段不应强制写入旧记录")
    }

    func testLegacyHistoryJSONLoadsThroughStoreAndAllowsSavingNewFields() throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("MiniSkydiveAuditTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try Data(legacyJSON.utf8).write(to: temp.appendingPathComponent("history.json"))

        let store = FileTaskHistoryStore(rootDirectory: temp)
        let loaded = store.load()
        XCTAssertEqual(loaded.map(\.goal), ["在美团买点宝宝蛋", "好，去街上", "普通"], "按开始时间倒序")
        XCTAssertNil(loaded.first?.turns)

        // 保存一条带新字段的新记录，再重启读取
        let turn = TaskTurnMetric(
            step: 1,
            screenshotSequence: 14,
            metrics: LlmCallMetrics(
                mode: .fastAction,
                model: "test-model",
                requestStartAt: Date(timeIntervalSince1970: 100),
                firstTokenAt: Date(timeIntervalSince1970: 100.5),
                firstLineAt: Date(timeIntervalSince1970: 100.8),
                streamEndAt: Date(timeIntervalSince1970: 101),
                payloadBytes: 12345,
                imageCount: 6,
                messageCount: 12,
                maxTokens: 768,
                temperature: 0.1,
                usagePromptTokens: 1000,
                usageCompletionTokens: 30,
                usageTotalTokens: 1030
            )
        )
        let audit = TaskAuditEvent(timestamp: Date(timeIntervalSince1970: 102),
                                   type: TaskAuditEventType.paymentGuard,
                                   name: "极速支付",
                                   payload: ["requiresConfirmation": .bool(true), "confidence": .double(0.42)])
        let record = TaskHistoryRecord(
            goal: "新任务",
            startedAt: Date(timeIntervalSince1970: 200),
            outcome: .stopped,
            finalMessage: "已停止",
            screenshots: [
                TaskHistoryScreenshot(
                    sequence: 1, pixelWidth: 804, pixelHeight: 1748,
                    capturedAt: Date(timeIntervalSince1970: 201), reference: "screenshots/x/1-a.jpg",
                    originalPixelWidth: 804, originalPixelHeight: 1748,
                    storedPixelWidth: 414, storedPixelHeight: 900,
                    role: TaskScreenshotRole.verification.rawValue,
                    originalReference: "originals/x/1-a.jpg"
                )
            ],
            turns: [turn],
            auditEvents: [audit],
            configSnapshot: TaskConfigSnapshot(model: "test-model", maxSteps: 24, fastMaxTokens: 768, keepRecentImages: 6)
        )
        store.save(record)

        let reopened = FileTaskHistoryStore(rootDirectory: temp)
        let all = reopened.load()
        XCTAssertEqual(all.count, 4)
        let saved = try XCTUnwrap(all.first { $0.id == record.id })
        XCTAssertEqual(saved, record, "新字段写入/读取往返一致")
        XCTAssertEqual(saved.turns?.first?.payloadBytes, 12345)
        XCTAssertEqual(saved.turns?.first?.usageTotalTokens, 1030)
        XCTAssertEqual(saved.turns?.first?.firstLineAt?.timeIntervalSince1970 ?? 0, 100.8, accuracy: 0.0001)
        let savedEvent = try XCTUnwrap(saved.auditEvents?.first)
        XCTAssertEqual(savedEvent.type, TaskAuditEventType.paymentGuard)
        let savedPayload = try XCTUnwrap(savedEvent.payload)
        XCTAssertEqual(savedPayload["requiresConfirmation"], JSONValue.bool(true))
        XCTAssertEqual(savedPayload["confidence"]?.doubleValue ?? -1, 0.42, accuracy: 0.0001)
        XCTAssertEqual(saved.configSnapshot?.model, "test-model")
        XCTAssertEqual(saved.configSnapshot?.keepRecentImages, 6)
        XCTAssertEqual(saved.screenshots.first?.storedPixelWidth, 414)
        XCTAssertEqual(saved.screenshots.first?.storedPixelHeight, 900)
        XCTAssertEqual(saved.screenshots.first?.originalPixelWidth, 804)
        XCTAssertTrue(saved.screenshots.first?.isVerification ?? false)
        XCTAssertEqual(saved.screenshots.first?.originalReference, "originals/x/1-a.jpg")

        // 旧记录仍可正常读取
        let legacy = try XCTUnwrap(all.first { $0.id.uuidString == "D57B6566-1644-4076-ABFA-F5B5E883678F" })
        XCTAssertNil(legacy.turns)
        XCTAssertEqual(legacy.screenshots.first?.pixelWidth, 804)
    }

    // MARK: - JSONValue / 新类型往返

    func testJSONValueRoundTripAndAccessors() throws {
        let values: [JSONValue] = [
            .string("支付"), .int(42), .double(0.5), .bool(true), .null,
            .array([.string("a"), .int(1)]),
            .object(["k": .bool(false), "n": .double(1.25)])
        ]
        let data = try JSONEncoder().encode(values)
        let decoded = try JSONDecoder().decode([JSONValue].self, from: data)
        XCTAssertEqual(decoded, values)
        XCTAssertEqual(values[0].stringValue, "支付")
        XCTAssertEqual(values[1].intValue, 42)
        XCTAssertEqual(values[2].doubleValue ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(values[3].boolValue, true)
        XCTAssertNil(values[4].stringValue)

        let fromAny = JSONValue(any: ["text": "abc", "count": 3, "flag": true, "ratio": 1.5, "list": [1, 2]])
        guard case .object(let dict) = fromAny else { return XCTFail("应为 object") }
        XCTAssertEqual(dict["text"], .string("abc"))
        XCTAssertEqual(dict["count"], .int(3))
        XCTAssertEqual(dict["flag"], .bool(true))
        XCTAssertEqual(dict["ratio"], .double(1.5))
        XCTAssertEqual(dict["list"], .array([.int(1), .int(2)]))
        XCTAssertEqual(JSONValue(any: nil), .null)
    }

    func testTaskTurnMetricMapsFromLlmCallMetricsAndMergesStages() {
        let start = Date(timeIntervalSince1970: 500)
        let metrics = LlmCallMetrics(
            mode: .slowReflect,
            model: "m1",
            requestStartAt: start,
            firstTokenAt: start.addingTimeInterval(0.2),
            firstLineAt: start.addingTimeInterval(0.6),
            streamEndAt: start.addingTimeInterval(1.0),
            payloadBytes: 2048,
            imageCount: 3,
            messageCount: 9,
            maxTokens: 6144,
            temperature: 0.2,
            usagePromptTokens: 100,
            usageCompletionTokens: 20,
            usageTotalTokens: 120
        )
        var turn = TaskTurnMetric(step: 2, screenshotSequence: 5, metrics: metrics, turnId: "turn-2")
        XCTAssertEqual(turn.model, "m1")
        XCTAssertEqual(turn.callMode, "slowReflect")
        XCTAssertEqual(turn.payloadBytes, 2048)
        XCTAssertEqual(turn.imageCount, 3)
        XCTAssertEqual(turn.messageCount, 9)
        XCTAssertEqual(turn.usageTotalTokens, 120)
        XCTAssertEqual(turn.totalMs ?? -1, 1000, accuracy: 0.001)

        var actionStage = TaskTurnMetric()
        actionStage.actionRaw = "click 100 200"
        actionStage.actionRpcMs = 1550
        actionStage.settleChanged = false
        actionStage.samePage = true
        turn = turn.merged(with: actionStage)
        XCTAssertEqual(turn.model, "m1", "合并不清除已有模型指标")
        XCTAssertEqual(turn.actionRaw, "click 100 200")
        XCTAssertEqual(turn.actionRpcMs, 1550)
        XCTAssertEqual(turn.settleChanged, false)
        XCTAssertEqual(turn.samePage, true)

        var record = TaskHistoryRecord(goal: "g")
        record.appendTurnMetric(TaskTurnMetric(step: 2, screenshotSequence: 5, metrics: metrics))
        var reflectStage = TaskTurnMetric()
        reflectStage.step = 2
        reflectStage.screenshotSequence = 5
        reflectStage.reflectMs = 2400
        reflectStage.reflectDecision = "continue"
        record.appendTurnMetric(reflectStage)
        XCTAssertEqual(record.turns?.count, 1, "同 step/截图序号应合并")
        XCTAssertEqual(record.turns?.first?.reflectMs, 2400)
        XCTAssertEqual(record.turns?.first?.payloadBytes, 2048)

        record.appendAuditEvent(TaskAuditEvent(type: TaskAuditEventType.taskStart))
        record.appendAuditEvent(TaskAuditEvent(type: TaskAuditEventType.asrFinal, name: "打开微信"))
        XCTAssertEqual(record.auditEvents?.map(\.type), [TaskAuditEventType.taskStart, TaskAuditEventType.asrFinal])
    }

    func testConfigSnapshotFromSettingsCapturesModelAndPromptVersion() {
        let settings = AppSettings(
            llm: LlmSettings(baseURL: "https://llm.test/v1", apiKey: "k", model: " deepseek-v3.2 ", maxSteps: 18),
            asr: ASRSettings(provider: .system, enabled: true, language: "zh-CN", extraContextualStrings: ["粑粑柑", "扫呗"])
        )
        let snapshot = TaskConfigSnapshot(settings: settings)
        XCTAssertEqual(snapshot.model, "deepseek-v3.2", "模型名应去空白")
        XCTAssertEqual(snapshot.maxSteps, 18)
        XCTAssertEqual(snapshot.fastMaxTokens, 768)
        XCTAssertEqual(snapshot.fastTemperature, 0.1)
        XCTAssertEqual(snapshot.slowReflectMaxTokens, 6144)
        XCTAssertEqual(snapshot.slowTemperature, 0.2)
        XCTAssertEqual(snapshot.keepRecentImages, 6)
        XCTAssertEqual(snapshot.maxScreenshotsPerTask, 6)
        XCTAssertEqual(snapshot.maxVerificationScreenshots, 12)
        XCTAssertEqual(snapshot.maxOriginalsPerTask, 12)
        XCTAssertEqual(snapshot.asrProvider, "system")
        XCTAssertEqual(snapshot.asrExtraContextualStringsCount, 2)
        XCTAssertEqual(snapshot.systemPromptByteCount, MobilePrompts.systemPrompt.utf8.count)
        XCTAssertEqual(snapshot.systemPromptHash, TaskConfigSnapshot.stableHash(MobilePrompts.systemPrompt))

        // 空字段解码兼容
        let empty = try? JSONDecoder().decode(TaskConfigSnapshot.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, TaskConfigSnapshot())
    }
}
