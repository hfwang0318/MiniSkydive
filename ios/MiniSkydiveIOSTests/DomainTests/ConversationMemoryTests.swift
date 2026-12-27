import XCTest
@testable import MiniSkydiveIOS

final class ConversationMemoryTests: XCTestCase {

    private func frame(seq: Int, data: Data = Data([1, 2, 3, 4]), width: Int = 100, height: Int = 200) -> ScreenSnapshot {
        ScreenSnapshot(jpegData: data, pixelWidth: width, pixelHeight: height, scale: 2, sequence: seq,
                       capturedAt: Date(timeIntervalSince1970: TimeInterval(seq)))
    }

    func testSystemPromptAlwaysFirst() {
        let memory = ConversationMemory()
        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages.count, 1, "空记忆只有 system prompt")
        XCTAssertEqual(messages.first?.role, .system)
        XCTAssertEqual(messages.first?.text, MobilePrompts.systemPrompt)
        XCTAssertNil(messages.first?.imageJPEGBase64)
        XCTAssertTrue(MobilePrompts.systemPrompt.contains("iPhone"), "系统提示词应面向 iPhone")
        XCTAssertFalse(MobilePrompts.systemPrompt.contains("Android phone"), "不应残留 Android phone 字样")
        XCTAssertTrue(MobilePrompts.systemPrompt.contains("[MODE: FAST_ACTION]"))
        XCTAssertTrue(MobilePrompts.systemPrompt.contains("[MODE: SLOW_REFLECT]"))

        memory.appendUser("hello")
        memory.appendAssistant("hi")
        let after = memory.buildOpenAIMessages()
        XCTAssertEqual(after.first?.role, .system, "追加对话后 system prompt 仍在首条")
        XCTAssertEqual(after.first?.text, MobilePrompts.systemPrompt)
        XCTAssertEqual(after.count, 3)
    }

    func testSystemPromptIsIOSSpecific() {
        let prompt = MobilePrompts.systemPrompt
        // 两段模式协议头保持不变（SkydiveBrain 依赖）
        XCTAssertTrue(prompt.contains("[MODE: FAST_ACTION]"))
        XCTAssertTrue(prompt.contains("[MODE: SLOW_REFLECT]"))
        // 只把 iOS 执行桥真正支持的指令列为可用动作
        for verb in ["click", "double_click", "right_click", "drag", "scroll", "type \"", "press", "open_app", "open_url", "wait", "say", "noop", "done"] {
            XCTAssertTrue(prompt.contains(verb), "提示词应包含 iOS 支持的指令：\(verb)")
        }
        for removedBullet in ["- `pen", "- `ellipse", "- `circle", "- `clear", "- `caption", "- `label"] {
            XCTAssertFalse(prompt.contains(removedBullet), "不应再把 iOS 忽略的动作列为可用指令：\(removedBullet)")
        }
        XCTAssertFalse(prompt.contains("`back`"), "iOS 没有 back 按键")
        XCTAssertFalse(prompt.contains("`recent`"), "iOS 没有 recent 按键")
        // iOS 专用规则
        XCTAssertTrue(prompt.contains("App-Prefs:root"), "系统设置应使用 open_url App-Prefs:root")
        XCTAssertTrue(prompt.contains("press home"), "应提示用 press home 返回主屏")
        XCTAssertTrue(prompt.contains("1206x2622 px"), "坐标说明以 iPhone 截图像素分辨率为例")
        XCTAssertFalse(prompt.contains("Android"), "不应残留 Android 字样")
    }

    func testRecentImagesKeepBase64OlderDegradeToText() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 100, keepRecentImages: 2)
        for i in 1...4 {
            let data = Data([UInt8(i), UInt8(i), UInt8(i)])
            memory.appendUser("step \(i)", frame: frame(seq: i, data: data))
            memory.appendAssistant("reply \(i)")
        }
        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages.count, 1 + 8, "1 条 system + 4 轮 user/assistant")
        XCTAssertEqual(messages[0].role, .system)

        // 前两轮带图消息应降级为文本
        let firstUser = messages[1]
        XCTAssertEqual(firstUser.role, .user)
        XCTAssertNil(firstUser.imageJPEGBase64, "较早的截图不应再携带 base64")
        XCTAssertTrue(firstUser.text.contains("[Historical screenshot seq=1 (100x200)]"), "应标注历史截图信息")

        let secondUser = messages[3]
        XCTAssertNil(secondUser.imageJPEGBase64)
        XCTAssertTrue(secondUser.text.contains("[Historical screenshot seq=2 (100x200)]"))

        // 最近两张图保留 base64
        let thirdUser = messages[5]
        XCTAssertEqual(thirdUser.role, .user)
        XCTAssertEqual(thirdUser.imageJPEGBase64, Data([3, 3, 3]).base64EncodedString(), "最近第 3 轮应保留 base64")
        XCTAssertEqual(thirdUser.text, "step 3")

        let fourthUser = messages[7]
        XCTAssertEqual(fourthUser.imageJPEGBase64, Data([4, 4, 4]).base64EncodedString(), "最近第 4 轮应保留 base64")
        XCTAssertFalse(fourthUser.text.contains("[Historical screenshot"), "保留图片时不再附加历史说明")

        // assistant 消息不带图
        XCTAssertEqual(messages[2].role, .assistant)
        XCTAssertEqual(messages[2].text, "reply 1")
        XCTAssertNil(messages[2].imageJPEGBase64)
    }

    func testCompactionArchivesOldestPairsAndKeepsRecent() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 10, keepRecentImages: 4)
        for i in 1...4 {
            memory.appendUser("goal \(i)", frame: frame(seq: i))
            memory.appendAssistant("answer \(i)")
        }
        XCTAssertEqual(memory.turnCount, 8, "未超上限不压缩")
        XCTAssertEqual(memory.archivedCount, 0)

        memory.appendUser("goal 5", frame: frame(seq: 5))
        XCTAssertEqual(memory.turnCount, 9, "8→9 仍在 10 上限内")
        XCTAssertEqual(memory.archivedCount, 0)
        memory.appendAssistant("answer 5")
        XCTAssertEqual(memory.turnCount, 10, "9→10 仍在上限内")
        XCTAssertEqual(memory.archivedCount, 0)

        memory.appendUser("goal 6", frame: frame(seq: 6))
        XCTAssertEqual(memory.turnCount, 9, "10→11 超过上限触发压缩：移除最旧两条后剩 9")
        XCTAssertEqual(memory.archivedCount, 1, "应归档最旧的一对")

        memory.appendAssistant("answer 6")
        XCTAssertEqual(memory.turnCount, 10)
        XCTAssertEqual(memory.archivedCount, 1)

        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages[0].role, .system)
        XCTAssertEqual(messages[1].role, .user, "归档摘要作为 user 消息")
        XCTAssertTrue(messages[1].text.hasPrefix("[ARCHIVED PHONE MEMORY SUMMARY]\n- ["))
        XCTAssertTrue(messages[1].text.contains("user: goal 1 -> agent: answer 1"), "最早的一对应进入归档")
        XCTAssertEqual(messages[2].role, .assistant)
        XCTAssertEqual(messages[2].text, "Acknowledged prior phone history.")

        let joined = messages.dropFirst(3).map(\.text).joined(separator: "\n")
        XCTAssertTrue(joined.contains("goal 2"), "较新对话应保留在正文")
        XCTAssertTrue(joined.contains("goal 6"), "最新对话应保留")
        XCTAssertFalse(joined.contains("goal 1"), "已归档的旧对话不应再出现在正文")
    }

    func testCompactionIgnoresModeHeaderWhenArchiving() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 8, keepRecentImages: 4)
        memory.appendUser("[MODE: FAST_ACTION]\nScreen resolution: 100x200 px.\nUser instruction: 打开微信", frame: frame(seq: 1))
        memory.appendAssistant("open_app \"微信\"")
        for i in 2...5 {
            memory.appendUser("goal \(i)", frame: frame(seq: i))
            memory.appendAssistant("answer \(i)")
        }
        XCTAssertEqual(memory.turnCount, 8, "10 条超过上限 8，归档最旧一对后保留 8 条")
        XCTAssertEqual(memory.archivedCount, 1)
        let summary = memory.buildOpenAIMessages()[1].text
        XCTAssertTrue(summary.contains("user: Screen resolution: 100x200 px. -> agent: open_app \"微信\""),
                      "归档摘要应跳过 [MODE:...] 行取首行有效内容")
        XCTAssertFalse(summary.contains("user: [MODE:"))
    }

    func testCompactionSummaryCappedAt40Lines() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 10, keepRecentImages: 4)
        for i in 1...50 {
            memory.appendUser("goal \(i)", frame: frame(seq: i))
            memory.appendAssistant("answer \(i)")
        }
        XCTAssertEqual(memory.archivedCount, 40, "归档摘要最多保留 40 行")
        let summary = memory.buildOpenAIMessages()[1].text
        let lines = summary.split(separator: "\n").dropFirst()
        XCTAssertEqual(lines.count, 40)
        XCTAssertTrue(summary.contains("user: goal 6 -> agent: answer 6"), "超出 40 行后应丢弃最旧记录")
        XCTAssertTrue(summary.contains("user: goal 45 -> agent: answer 45"), "应保留较新的归档记录")
        XCTAssertFalse(summary.contains("user: goal 5 -> agent: answer 5"))
    }

    func testRecordUserCancellationWritesTwoTurns() {
        let memory = ConversationMemory()
        memory.recordUserCancellation(reason: "user_stop")
        XCTAssertEqual(memory.turnCount, 2)
        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[1].role, .user)
        XCTAssertTrue(messages[1].text.contains("[USER STOPPED TASK (user_stop)]"))
        XCTAssertTrue(messages[1].text.contains("Do NOT resume or repeat it."))
        XCTAssertEqual(messages[2].role, .assistant)
        XCTAssertEqual(messages[2].text, "Understood — stopped immediately and will wait for new instructions.")
    }

    func testClearRemovesTurnsAndArchive() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 10, keepRecentImages: 4)
        for i in 1...8 {
            memory.appendUser("goal \(i)", frame: frame(seq: i))
            memory.appendAssistant("answer \(i)")
        }
        memory.recordUserCancellation(reason: "user_stop")
        XCTAssertGreaterThan(memory.archivedCount, 0, "前置：已产生归档")
        XCTAssertGreaterThan(memory.turnCount, 0)

        memory.clear()
        XCTAssertEqual(memory.turnCount, 0)
        XCTAssertEqual(memory.archivedCount, 0)
        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages.count, 1, "清空后只剩 system prompt")
        XCTAssertEqual(messages.first?.role, .system)
    }

    func testBlankAssistantBecomesNoop() {
        let memory = ConversationMemory()
        memory.appendAssistant("   ")
        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[1].role, .assistant)
        XCTAssertEqual(messages[1].text, "noop")
    }

    // MARK: - 图片 base64 缓存（报告 Top 4 / §8 机会①）

    func testBase64IsEncodedOncePerFrameAndReusedAcrossBuilds() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 100, keepRecentImages: 6)
        let data1 = Data([1, 2, 3, 4])
        let data2 = Data([5, 6, 7, 8])
        memory.appendUser("step 1", frame: frame(seq: 1, data: data1))
        memory.appendAssistant("reply 1")
        memory.appendUser("step 2", frame: frame(seq: 2, data: data2))
        memory.appendAssistant("reply 2")

        let first = memory.buildOpenAIMessages()
        XCTAssertEqual(memory.base64EncodingCount, 2, "两帧各编码一次")
        let firstBase64_1 = first.first { $0.text == "step 1" }?.imageJPEGBase64
        let firstBase64_2 = first.first { $0.text == "step 2" }?.imageJPEGBase64
        XCTAssertEqual(firstBase64_1, data1.base64EncodedString())
        XCTAssertEqual(firstBase64_2, data2.base64EncodedString())

        let second = memory.buildOpenAIMessages()
        XCTAssertEqual(memory.base64EncodingCount, 2, "重复构建不应再次编码同一帧")
        let secondBase64_1 = second.first { $0.text == "step 1" }?.imageJPEGBase64
        let secondBase64_2 = second.first { $0.text == "step 2" }?.imageJPEGBase64
        XCTAssertEqual(secondBase64_1, firstBase64_1, "同一帧多次构建 base64 一致")
        XCTAssertEqual(secondBase64_2, firstBase64_2)
    }

    func testBase64CacheRespectsKeepRecentImagesLimitAndReleasesOldFrames() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 100, keepRecentImages: 2)
        for i in 1...4 {
            let data = Data([UInt8(i), UInt8(i), UInt8(i)])
            memory.appendUser("step \(i)", frame: frame(seq: i, data: data))
            memory.appendAssistant("reply \(i)")
        }
        let first = memory.buildOpenAIMessages()
        XCTAssertEqual(memory.base64EncodingCount, 2, "只有最近 2 张图需要编码，旧图降级为文本")
        XCTAssertEqual(first.compactMap(\.imageJPEGBase64).count, 2, "最多保留 keepRecentImages 张带图")

        // 再追加一帧：窗口前移，新的帧编码一次；已出窗的帧不会重新编码。
        memory.appendUser("step 5", frame: frame(seq: 5, data: Data([9, 9, 9])))
        memory.appendAssistant("reply 5")
        let second = memory.buildOpenAIMessages()
        XCTAssertEqual(memory.base64EncodingCount, 3, "仅新进入窗口的一帧新增一次编码")
        XCTAssertEqual(second.compactMap(\.imageJPEGBase64).count, 2)
        let texts = second.map(\.text)
        XCTAssertTrue(texts.contains { $0.contains("step 3") && !$0.contains("step 5") } || texts.contains("step 3"))
        let userWithHistory = second.first { $0.text.contains("[Historical screenshot seq=3") }
        XCTAssertNotNil(userWithHistory, "旧帧应降级为文本占位")
        XCTAssertNil(userWithHistory?.imageJPEGBase64)

        // 多次构建计数保持稳定
        _ = memory.buildOpenAIMessages()
        XCTAssertEqual(memory.base64EncodingCount, 3)
    }

    func testCompactionDropsOldFramesFromFutureBuilds() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 6, keepRecentImages: 2)
        for i in 1...10 {
            memory.appendUser("goal \(i)", frame: frame(seq: i, data: Data([UInt8(i)])))
            memory.appendAssistant("answer \(i)")
        }
        XCTAssertGreaterThan(memory.archivedCount, 0)
        let messages = memory.buildOpenAIMessages()
        XCTAssertEqual(messages.compactMap(\.imageJPEGBase64).count, 2, "压缩后仍只发送最近 2 张图")
        let joined = messages.map(\.text).joined(separator: "\n")
        XCTAssertFalse(joined.contains("seq=1 "), "已压缩归档的旧帧不再出现在正文")
    }

    // MARK: - 跨任务记忆边界（报告 §6 风险）

    func testBeginNewTaskInsertsBoundaryAndDropsPreviousTaskImagesButKeepsText() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 100, keepRecentImages: 6)
        memory.beginNewTask(goal: "在美团买一个粑粑柑")
        memory.appendUser("用户: 在美团买点粑粑柑", frame: frame(seq: 1))
        memory.appendAssistant("click 100 200")
        memory.appendUser("用户: 看一下地址", frame: frame(seq: 2))
        memory.appendAssistant("say \"地址是 xxx\"")

        // 第二次任务边界：新任务目标，上一任务截图不再作为图片上下文，文本与边界提示保留。
        memory.beginNewTask(goal: "打开微信")
        memory.appendUser("打开微信", frame: frame(seq: 3))
        memory.appendAssistant("open_app \"微信\"")

        let messages = memory.buildOpenAIMessages()
        let boundary = messages.first { $0.text.hasPrefix("[NEW TASK]") }
        XCTAssertNotNil(boundary, "应插入 [NEW TASK] 边界提示")
        XCTAssertTrue(boundary?.text.contains("购物车/结算页面") ?? false, "边界提示应警告不要沿用旧结算页")
        XCTAssertTrue(boundary?.text.contains("打开微信") ?? false, "边界提示应包含当前目标")
        XCTAssertNil(boundary?.imageJPEGBase64)

        // 文本上下文保留（支持“看地址”类跨任务延续）
        let joinedText = messages.map(\.text).joined(separator: "\n")
        XCTAssertTrue(joinedText.contains("在美团买点粑粑柑"))
        XCTAssertTrue(joinedText.contains("看一下地址"))
        XCTAssertTrue(joinedText.contains("地址是 xxx"))

        // 上一任务截图降级为文本占位并标注；不带图片 base64
        let oldFrameMessages = messages.filter { $0.text.contains("[Historical screenshot seq=1") }
        XCTAssertEqual(oldFrameMessages.count, 1)
        XCTAssertNil(oldFrameMessages.first?.imageJPEGBase64)
        XCTAssertTrue(oldFrameMessages.first?.text.contains("previous task screenshot omitted") ?? false)

        // 仅当前任务的截图作为图片发送
        let imageMessages = messages.filter { $0.imageJPEGBase64 != nil }
        XCTAssertEqual(imageMessages.count, 1, "只携带当前任务的截图")
        XCTAssertEqual(imageMessages.first?.text, "打开微信")
        XCTAssertEqual(imageMessages.first?.imageJPEGBase64, Data([1, 2, 3, 4]).base64EncodedString())
    }

    func testBeginNewTaskWithoutHistoryStillEmitsBoundaryAndLegacyBuildUnaffected() {
        let memory = ConversationMemory()
        XCTAssertFalse(memory.hasTaskBoundary)
        XCTAssertEqual(memory.currentTaskGeneration, 0)

        let legacy = ConversationMemory()
        legacy.appendUser("打开微信", frame: frame(seq: 1))
        let legacyMessages = legacy.buildOpenAIMessages()
        XCTAssertFalse(legacyMessages.contains { $0.text.hasPrefix("[NEW TASK]") },
                       "未调用 beginNewTask 的旧路径不应自动插入边界提示")
        XCTAssertEqual(legacyMessages.compactMap(\.imageJPEGBase64).count, 1)

        memory.beginNewTask(goal: "新任务")
        XCTAssertTrue(memory.hasTaskBoundary)
        XCTAssertEqual(memory.currentTaskGeneration, 1)
        let messages = memory.buildOpenAIMessages()
        XCTAssertTrue(messages.contains { $0.text.hasPrefix("[NEW TASK]") && $0.text.contains("新任务") })
    }

    func testMultipleTaskBoundariesAndCompactionKeepBoundaryAndOnlyCurrentTaskImages() {
        let memory = ConversationMemory(maxTurnsBeforeCompaction: 8, keepRecentImages: 3)
        for task in 1...4 {
            memory.beginNewTask(goal: "任务 \(task)")
            for step in 1...4 {
                let seq = task * 10 + step
                memory.appendUser("任务 \(task) 步骤 \(step)", frame: frame(seq: seq))
                memory.appendAssistant("reply \(task)-\(step)")
            }
        }
        XCTAssertGreaterThan(memory.archivedCount, 0, "前置：应触发压缩")

        let messages = memory.buildOpenAIMessages()
        let boundary = messages.first { $0.text.hasPrefix("[NEW TASK]") }
        XCTAssertNotNil(boundary, "多次边界与压缩后边界提示仍保留")
        XCTAssertTrue(boundary?.text.contains("任务 4") ?? false)
        let imageMessages = messages.filter { $0.imageJPEGBase64 != nil }
        XCTAssertGreaterThanOrEqual(imageMessages.count, 1)
        XCTAssertLessThanOrEqual(imageMessages.count, 3, "图片数不超过 keepRecentImages")
        XCTAssertTrue(imageMessages.allSatisfy { $0.text.contains("任务 4") },
                      "压缩/多次边界后只发送当前任务（任务 4）的截图")
        let joined = messages.map(\.text).joined(separator: "\n")
        XCTAssertTrue(joined.contains("任务 4 步骤 4"), "当前任务文本保留")
        XCTAssertTrue(joined.contains("任务 3"), "旧任务文本在压缩摘要/历史中保留作参考")
    }
}
