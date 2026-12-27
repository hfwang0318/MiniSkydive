import Foundation

@MainActor
final class SkydiveBrain {
    private let screenshotSource: ScreenshotSource
    private let executor: AutomationExecutor
    private let llm: LlmService
    private let settingsProvider: () -> LlmSettings
    let memory: ConversationMemory

    private var activeTask: Task<Void, Never>?
    private var continuation: AsyncStream<BrainEvent>.Continuation?
    private var generation: Int = 0
    private var running = false

    private static let maxFastBurst = 6
    /// 模型连续只输出 iOS 不支持/被忽略指令时的最大重试轮数，超过后明确失败而不是假装完成
    private static let maxInvalidTurns = 3

    init(screenshotSource: ScreenshotSource,
         executor: AutomationExecutor,
         llm: LlmService,
         settingsProvider: @escaping () -> LlmSettings,
         memory: ConversationMemory = ConversationMemory()) {
        self.screenshotSource = screenshotSource
        self.executor = executor
        self.llm = llm
        self.settingsProvider = settingsProvider
        self.memory = memory
    }

    var isRunning: Bool { running }
    var currentGeneration: Int { generation }

    /// 开始新任务（若正在运行会先停止并记录取消）。按序产出事件，终态（completed/failed/stopped）之后流结束。
    func startTask(goal: String) -> AsyncStream<BrainEvent> {
        if running || activeTask != nil {
            stop()
        }
        generation += 1
        let myGen = generation
        running = true
        let stream = AsyncStream<BrainEvent>(bufferingPolicy: .unbounded) { [weak self] cont in
            self?.continuation = cont
            cont.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    Task { @MainActor [weak self] in
                        self?.handleConsumerCancellation(gen: myGen)
                    }
                }
            }
        }
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runLoop(goal: goal, myGen: myGen)
        }
        return stream
    }

    /// 用户停止：取消在途 LLM 请求与循环、写入取消记忆、产出 .phase(.stopped) 并结束流。同步、幂等。
    func stop() {
        let wasActive = running
        generation += 1
        llm.cancelActiveCall()
        activeTask?.cancel()
        activeTask = nil
        let cont = continuation
        continuation = nil
        running = false
        if wasActive {
            memory.recordUserCancellation(reason: "user_stop")
            cont?.yield(.phase(.stopped))
        }
        cont?.finish()
    }

    /// 清空会话记忆（若在运行先 stop）。
    func clearSession() {
        if running || activeTask != nil {
            stop()
        }
        memory.clear()
    }

    // MARK: - Stream helpers

    private func emit(_ event: BrainEvent, gen: Int) {
        guard gen == generation, running else { return }
        continuation?.yield(event)
    }

    private func finishStream(gen: Int) {
        guard gen == generation else { return }
        running = false
        generation += 1
        activeTask = nil
        let cont = continuation
        continuation = nil
        cont?.finish()
    }

    private func handleConsumerCancellation(gen: Int) {
        guard gen == generation, running else { return }
        generation += 1
        llm.cancelActiveCall()
        activeTask?.cancel()
        activeTask = nil
        continuation = nil
        running = false
        memory.recordUserCancellation(reason: "consumer_cancelled")
    }

    // MARK: - Closed loop

    private func runLoop(goal: String, myGen: Int) async {
        let settings = settingsProvider()
        guard settings.isConfigured else {
            let message = "请先在设置中填写模型配置（Base URL / Model / API Key）"
            emit(.caption(message), gen: myGen)
            emit(.step(StepLogEntry(step: 0, kind: .error, text: message)), gen: myGen)
            emit(.phase(.failed(message: message)), gen: myGen)
            finishStream(gen: myGen)
            return
        }

        let maxSteps = min(max(settings.maxSteps, 2), 48)
        var totalSteps = 0
        var burstSteps = 0
        var lastExecutedCmd: ActionCommand?
        var duplicateActionStreak = 0
        var invalidTurnStreak = 0
        var reflectionHint = ""
        var warnedOverlayRaw: Set<String> = []

        do {
            stepLoop: while totalSteps < maxSteps {
                if Task.isCancelled || myGen != generation { return }
                emit(.phase(.working(detail: String(goal.prefix(32)))), gen: myGen)

                let rawSnap: ScreenSnapshot
                do {
                    rawSnap = try await screenshotSource.captureScreenshot()
                } catch {
                    if Task.isCancelled || myGen != generation { return }
                    let msg = error.localizedDescription
                    emit(.caption("无法截取屏幕：\(msg)"), gen: myGen)
                    emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: "无法截取屏幕：\(msg)")), gen: myGen)
                    emit(.phase(.failed(message: "无法截取屏幕：\(msg)")), gen: myGen)
                    finishStream(gen: myGen)
                    return
                }
                if Task.isCancelled || myGen != generation { return }
                emit(.screenshot(rawSnap), gen: myGen)

                let promptSnap = applyCrosshairIfNeeded(rawSnap, lastCmd: lastExecutedCmd)
                let userPrompt = buildFastStepPrompt(
                    goal: goal,
                    snap: promptSnap,
                    stepIndex: totalSteps,
                    lastCmd: lastExecutedCmd,
                    planHint: reflectionHint
                )
                memory.appendUser(userPrompt, frame: promptSnap)
                let messages = memory.buildOpenAIMessages()

                var lineParser = LineActionParser()
                var parsedCommands: [ActionCommand] = []
                var spokenTextsInTurn: [String] = []
                var spokenSet: Set<String> = []
                var rawOutput = ""

                let llmStream = llm.streamFastAction(settings: settings, messages: messages)
                for try await chunk in llmStream {
                    if Task.isCancelled || myGen != generation { return }
                    rawOutput += chunk
                    let ready = lineParser.feed(chunk)
                    for cmd in ready {
                        parsedCommands.append(cmd)
                        handleStreamedCommand(
                            cmd,
                            step: totalSteps,
                            spokenTextsInTurn: &spokenTextsInTurn,
                            spokenSet: &spokenSet,
                            warnedOverlayRaw: &warnedOverlayRaw,
                            gen: myGen
                        )
                    }
                }
                if Task.isCancelled || myGen != generation { return }

                for cmd in lineParser.flush() {
                    parsedCommands.append(cmd)
                    handleStreamedCommand(
                        cmd,
                        step: totalSteps,
                        spokenTextsInTurn: &spokenTextsInTurn,
                        spokenSet: &spokenSet,
                        warnedOverlayRaw: &warnedOverlayRaw,
                        gen: myGen
                    )
                }
                if Task.isCancelled || myGen != generation { return }

                if parsedCommands.isEmpty {
                    // 模型返回纯文字回答而非 DSL 指令 → 直接作为口播回答并完成任务
                    let prose = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                    memory.appendAssistant(prose.isEmpty ? "noop" : prose)
                    if !prose.isEmpty {
                        emit(.caption(String(prose.prefix(240))), gen: myGen)
                    }
                    emit(.phase(.completed(summary: prose.isEmpty ? "已完成" : prose)), gen: myGen)
                    finishStream(gen: myGen)
                    return
                }

                memory.appendAssistant(parsedCommands.map(\.raw).joined(separator: "\n"))

                var didUiMutationInTurn = false
                var didWaitInTurn = false
                var ignoredCommandsInTurn: [String] = []
                let sawDoneCmd = parsedCommands.last(where: { $0.verb == .done })
                let sawNoopCmd = parsedCommands.contains(where: { $0.verb == .noop })
                var sawEscalate = parsedCommands.contains(where: { $0.verb == .escalate })

                var idx = 0
                executionLoop: while idx < parsedCommands.count {
                    if Task.isCancelled || myGen != generation { return }
                    let cmd = parsedCommands[idx]
                    switch cmd.verb {
                    case .noop, .say, .done:
                        // noop：无事可做；say：流式期间已播报；done：通过 sawDoneCmd 追踪
                        break

                    case .caption, .label, .marker, .pen, .clear:
                        // overlay 指令（caption/label/marker/pen/clear）：iOS 端不支持，记录为被忽略
                        ignoredCommandsInTurn.append(cmd.raw)
                        break

                    case .escalate:
                        sawEscalate = true
                        break executionLoop

                    case .wait:
                        // 经执行桥映射到 iCTRL wait RPC；不算 UI 变更、不 break
                        await executeLogged(cmd, snapshot: rawSnap, step: totalSteps, gen: myGen)
                        if Task.isCancelled || myGen != generation { return }
                        didWaitInTurn = true
                        lastExecutedCmd = cmd

                    case .click, .double_click, .right_click:
                        if cmd.isOverlay {
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        }
                        if let last = lastExecutedCmd,
                           last.verb == cmd.verb,
                           abs(last.x - cmd.x) <= 24,
                           abs(last.y - cmd.y) <= 24 {
                            duplicateActionStreak += 1
                            if duplicateActionStreak >= 2 {
                                sawEscalate = true
                                break executionLoop
                            }
                        } else {
                            duplicateActionStreak = 0
                        }
                        let stepNo = totalSteps
                        let outcome = await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen)
                        if Task.isCancelled || myGen != generation { return }
                        if let outcome, outcome.status != .executed {
                            // 执行桥判定不支持/忽略：不算有效动作，交给回合收尾判定处理
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        }
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps += 1
                        burstSteps += 1

                        // 允许紧跟的 type（先点输入框再输入）在同轮 300ms 后继续执行
                        let nextVerb = idx + 1 < parsedCommands.count ? parsedCommands[idx + 1].verb : nil
                        if nextVerb == .type {
                            if !(await sleepCancellable(300)) { return }
                        } else {
                            if !(await sleepCancellable(320)) { return }
                            break executionLoop
                        }

                    case .type:
                        let stepNo = totalSteps
                        let outcome = await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen)
                        if Task.isCancelled || myGen != generation { return }
                        if let outcome, outcome.status != .executed {
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        }
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps += 1
                        burstSteps += 1

                        let nextCmd = idx + 1 < parsedCommands.count ? parsedCommands[idx + 1] : nil
                        if let nextCmd, nextCmd.verb == .press,
                           nextCmd.keys.contains(where: { $0 == "enter" || $0 == "return" || $0 == "search" }) {
                            if !(await sleepCancellable(160)) { return }
                        } else {
                            if !(await sleepCancellable(240)) { return }
                            break executionLoop
                        }

                    case .open_app, .open_url:
                        if let last = lastExecutedCmd,
                           last.verb == cmd.verb,
                           last.text.lowercased() == cmd.text.lowercased() {
                            duplicateActionStreak += 1
                            if duplicateActionStreak >= 1 {
                                // 刚启动过同一个 App/URL → 等待跳转后慢校验，而不是重复启动
                                if !(await sleepCancellable(900)) { return }
                                sawEscalate = true
                                break executionLoop
                            }
                        } else {
                            duplicateActionStreak = 0
                        }
                        let stepNo = totalSteps
                        let outcome = await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen)
                        if Task.isCancelled || myGen != generation { return }
                        if let outcome, outcome.status != .executed {
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        }
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps += 1
                        burstSteps += 1
                        if !(await sleepCancellable(1300)) { return }
                        break executionLoop

                    case .drag, .scroll, .press, .stroke, .circle, .ellipse, .move:
                        if cmd.isOverlay {
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        }
                        if let last = lastExecutedCmd, last.raw == cmd.raw {
                            duplicateActionStreak += 1
                            if duplicateActionStreak >= 2 {
                                sawEscalate = true
                                break executionLoop
                            }
                        } else {
                            duplicateActionStreak = 0
                        }
                        let stepNo = totalSteps
                        let outcome = await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen)
                        if Task.isCancelled || myGen != generation { return }
                        if let outcome, outcome.status != .executed {
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        }
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps += 1
                        burstSteps += 1
                        if !(await sleepCancellable(420)) { return }
                        break executionLoop
                    }
                    idx += 1
                }

                if Task.isCancelled || myGen != generation { return }
                if didUiMutationInTurn || didWaitInTurn {
                    invalidTurnStreak = 0
                }

                // 收尾判定（对齐 Android runClosedLoop）
                if let doneCmd = sawDoneCmd, !didUiMutationInTurn {
                    let doneMsg = doneCmd.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if spokenTextsInTurn.isEmpty && !doneMsg.isEmpty {
                        emit(.caption(doneMsg), gen: myGen)
                    }
                    emit(.phase(.completed(summary: doneMsg.isEmpty ? "已完成：\(goal)" : doneMsg)), gen: myGen)
                    finishStream(gen: myGen)
                    return
                }

                if !didUiMutationInTurn && !sawEscalate {
                    if didWaitInTurn {
                        // 仅 wait：模型只是等待页面/动画，不是任务完成；计数后重新截图继续
                        totalSteps += 1
                        continue stepLoop
                    }
                    // 只含被忽略/不支持的指令（且没有 say/noop/done）：属于无效输出，
                    // 不能当作“已完成”；写入纠错提示让模型重试，连续多次则明确失败。
                    let onlyIgnoredCommands = !ignoredCommandsInTurn.isEmpty
                        && spokenTextsInTurn.isEmpty
                        && !sawNoopCmd
                    if onlyIgnoredCommands {
                        invalidTurnStreak += 1
                        let raws = String(ignoredCommandsInTurn.joined(separator: "; ").prefix(120))
                        if invalidTurnStreak >= Self.maxInvalidTurns {
                            let msg = "模型连续 \(invalidTurnStreak) 轮只输出 iOS 不支持的指令（\(raws)），任务已停止"
                            emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: msg)), gen: myGen)
                            emit(.caption(msg), gen: myGen)
                            emit(.phase(.failed(message: msg)), gen: myGen)
                            finishStream(gen: myGen)
                            return
                        }
                        emit(.step(StepLogEntry(
                            step: totalSteps,
                            kind: .warning,
                            text: "模型只输出了 iOS 不支持的指令，已忽略并要求重新输出（\(invalidTurnStreak)/\(Self.maxInvalidTurns)）：\(raws)"
                        )), gen: myGen)
                        memory.appendUser(
                            "[INVALID OUTPUT] Your previous response only contained commands that iOS does not support and were ignored (\(raws)). " +
                            "Reply with ONE valid iOS FAST_ACTION command from the supported list " +
                            "(click / double_click / right_click / drag / scroll / type / press enter|home|lock|unlock / open_app / open_url / wait / say / noop / done) to continue the task."
                        )
                        totalSteps += 1
                        continue stepLoop
                    }
                    let spoken = spokenTextsInTurn.last ?? ""
                    let summary = spoken.isEmpty ? "已完成" : spoken
                    emit(.phase(.completed(summary: summary)), gen: myGen)
                    finishStream(gen: myGen)
                    return
                }

                // 慢校验
                let needSlowReflection = sawEscalate || sawDoneCmd != nil || burstSteps >= Self.maxFastBurst
                if needSlowReflection && totalSteps < maxSteps {
                    if Task.isCancelled || myGen != generation { return }
                    emit(.phase(.reflecting(detail: "正在验证执行结果…")), gen: myGen)
                    let verifySnap: ScreenSnapshot
                    if let captured = try? await screenshotSource.captureScreenshot() {
                        verifySnap = captured
                    } else {
                        verifySnap = rawSnap
                    }
                    if Task.isCancelled || myGen != generation { return }
                    let verifyAnnotated = applyCrosshairIfNeeded(verifySnap, lastCmd: lastExecutedCmd)
                    let reflectPrompt = "[MODE: SLOW_REFLECT]\n" +
                        "User goal: \(goal)\n" +
                        "Last action: `\(lastExecutedCmd?.raw ?? "none")`.\n" +
                        "Inspect the latest iPhone screenshot (\(verifyAnnotated.pixelWidth)x\(verifyAnnotated.pixelHeight) px) and return JSON ONLY: " +
                        "{\"task_completed\": true/false, \"should_continue\": true/false, \"next_action_plan\": \"...\"}"
                    memory.appendUser(reflectPrompt, frame: verifyAnnotated)
                    let reflectMessages = memory.buildOpenAIMessages()
                    let decision = try await llm.reflect(settings: settings, messages: reflectMessages)
                    if Task.isCancelled || myGen != generation { return }
                    let planEscaped = decision.nextActionPlan.replacingOccurrences(of: "\"", with: "'")
                    memory.appendAssistant(
                        "{\"task_completed\":\(decision.taskCompleted),\"should_continue\":\(decision.shouldContinue)," +
                        "\"next_action_plan\":\"\(planEscaped)\"}"
                    )
                    burstSteps = 0

                    if decision.taskCompleted {
                        let doneText = sawDoneCmd?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let summary = doneText.isEmpty ? "已完成：\(goal)" : doneText
                        if spokenTextsInTurn.isEmpty {
                            emit(.caption(summary), gen: myGen)
                        }
                        emit(.phase(.completed(summary: summary)), gen: myGen)
                        finishStream(gen: myGen)
                        return
                    }
                    if !decision.shouldContinue {
                        let plan = decision.nextActionPlan.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !plan.isEmpty {
                            emit(.caption(plan), gen: myGen)
                        }
                        emit(.phase(.completed(summary: plan.isEmpty ? "任务结束" : plan)), gen: myGen)
                        finishStream(gen: myGen)
                        return
                    }
                    reflectionHint = decision.nextActionPlan
                }
            }

            // 正常走完 while（总步数达到上限）
            if Task.isCancelled || myGen != generation { return }
            emit(.step(StepLogEntry(step: totalSteps, kind: .warning, text: "已达到最大步数（\(maxSteps)），任务停止")), gen: myGen)
            emit(.phase(.failed(message: "已达到最大步数（\(maxSteps)）")), gen: myGen)
            finishStream(gen: myGen)
        } catch {
            if Task.isCancelled || myGen != generation { return }
            if error is CancellationError {
                memory.recordUserCancellation(reason: "cancelled")
                emit(.phase(.stopped), gen: myGen)
                finishStream(gen: myGen)
                return
            }
            let msg = String(error.localizedDescription.prefix(140))
            emit(.caption("调用模型出错：\(msg)"), gen: myGen)
            emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: "调用模型出错：\(msg)")), gen: myGen)
            emit(.phase(.failed(message: "调用模型出错：\(msg)")), gen: myGen)
            finishStream(gen: myGen)
        }
    }

    // MARK: - Helpers

    private func handleStreamedCommand(
        _ cmd: ActionCommand,
        step: Int,
        spokenTextsInTurn: inout [String],
        spokenSet: inout Set<String>,
        warnedOverlayRaw: inout Set<String>,
        gen: Int
    ) {
        emit(.step(StepLogEntry(step: step, kind: .model, text: cmd.raw)), gen: gen)
        if cmd.isOverlay {
            if warnedOverlayRaw.insert(cmd.raw).inserted {
                emit(.step(StepLogEntry(
                    step: step,
                    kind: .warning,
                    text: "iOS 端暂不支持批注/覆盖层指令，已忽略：\(cmd.raw)"
                )), gen: gen)
            }
        } else if cmd.verb == .say && !cmd.text.isEmpty {
            if spokenSet.insert(cmd.text).inserted {
                spokenTextsInTurn.append(cmd.text)
                emit(.caption(cmd.text), gen: gen)
            }
        }
    }

    /// 执行并记录步骤；返回执行器结果（`.unsupported` / `.ignored` 由调用方按“未生效”处理），抛错时返回 nil。
    @discardableResult
    private func executeLogged(_ cmd: ActionCommand, snapshot: ScreenSnapshot?, step: Int, gen: Int) async -> ActionOutcome? {
        emit(.step(StepLogEntry(step: step, kind: .action, text: cmd.raw)), gen: gen)
        do {
            let outcome = try await executor.execute(cmd, snapshot: snapshot)
            if Task.isCancelled || gen != generation { return nil }
            let kind: StepLogEntry.Kind = outcome.status == .executed ? .result : .warning
            emit(.step(StepLogEntry(step: step, kind: kind, text: outcome.detail)), gen: gen)
            return outcome
        } catch {
            if Task.isCancelled || gen != generation { return nil }
            let msg = error.localizedDescription
            emit(.step(StepLogEntry(step: step, kind: .error, text: "执行失败：\(cmd.raw) → \(msg)")), gen: gen)
            return nil
        }
    }

    private func sleepCancellable(_ ms: Int) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private func applyCrosshairIfNeeded(_ snap: ScreenSnapshot, lastCmd: ActionCommand?) -> ScreenSnapshot {
        guard let lastCmd else { return snap }
        switch lastCmd.verb {
        case .click, .double_click, .right_click:
            return CrosshairRenderer.drawCrosshair(on: snap, x: lastCmd.x, y: lastCmd.y)
        default:
            return snap
        }
    }

    private func buildFastStepPrompt(
        goal: String,
        snap: ScreenSnapshot,
        stepIndex: Int,
        lastCmd: ActionCommand?,
        planHint: String
    ) -> String {
        var sb = "[MODE: FAST_ACTION]\n"
        sb += "Screen resolution: \(snap.pixelWidth)x\(snap.pixelHeight) px.\n"
        if stepIndex == 0 || lastCmd == nil {
            sb += "User instruction: \(goal)"
        } else {
            let crossNote: String
            if let lastCmd {
                switch lastCmd.verb {
                case .click, .double_click, .right_click:
                    crossNote = " (red crosshair marks last touch point)"
                default:
                    crossNote = ""
                }
            } else {
                crossNote = ""
            }
            sb += "Previous action: `\(lastCmd?.raw ?? "")`\(crossNote).\n"
            sb += "Continue achieving user goal: \(goal)"
        }
        if !planHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sb += "\nReflection hint: \(planHint)"
        }
        return sb
    }
}
