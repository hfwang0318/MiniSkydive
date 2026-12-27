import Foundation

/// 语音未说完时（partial）快模型试探一次安全准备动作的结果。
/// 只执行一条安全、可逆的指令；没有动作/不安全指令时 `acted == false` 且不写记忆。
struct PartialSpeculativeOutcome: Sendable {
    var acted: Bool = false
    var command: ActionCommand? = nil
    var raw: String = ""
    var detail: String = ""
    var spokenText: String? = nil
    var errorMessage: String? = nil
}

@MainActor
final class SkydiveBrain {
    private let screenshotSource: ScreenshotSource
    private let executor: AutomationExecutor
    private let llm: LlmService
    private let settingsProvider: () -> LlmSettings
    /// 是否启用零模型「即时快路径」（打开 App / URL、回桌面、锁屏、等待等单步简单指令）。
    private let instantCommandsEnabled: Bool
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
         memory: ConversationMemory = ConversationMemory(),
         instantCommandsEnabled: Bool = false) {
        self.screenshotSource = screenshotSource
        self.executor = executor
        self.llm = llm
        self.settingsProvider = settingsProvider
        self.memory = memory
        self.instantCommandsEnabled = instantCommandsEnabled
    }

    var isRunning: Bool { running }
    var currentGeneration: Int { generation }
    /// 是否启用快路径（含 partial 抢先执行的安全试探）；生产默认开启，测试夹具可按需关闭。
    var fastPathEnabled: Bool { instantCommandsEnabled }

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
        var consecutiveExecutionFailures = 0
        var reflectionHint = ""
        var warnedOverlayRaw: Set<String> = []

        // 零模型即时快路径：简单单步指令直接执行，不调用快速模型也不进入慢校验；
        // 执行失败（例如应用名解析不到）时再回落到正常模型闭环。
        if instantCommandsEnabled, let instantCmd = InstantCommandMatcher.match(goal) {
            let handled = await executeInstantCommand(instantCmd, goal: goal, gen: myGen)
            if handled { return }
        }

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
                /// 本轮成功的 UI 变更是否只包含“启动类”动作（打开 App / URL / 回桌面），用于免慢校验快速收尾
                var didSimpleLaunchInTurn = false
                var ignoredCommandsInTurn: [String] = []
                var failedCommandsInTurn: [(raw: String, message: String)] = []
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
                        switch await executeLogged(cmd, snapshot: rawSnap, step: totalSteps, gen: myGen) {
                        case .cancelled:
                            return
                        case .executed:
                            didWaitInTurn = true
                            lastExecutedCmd = cmd
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                        }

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
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen) {
                        case .cancelled:
                            return
                        case .rejected:
                            // 执行桥判定不支持/忽略：不算有效动作，交给回合收尾判定处理
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed:
                            lastExecutedCmd = cmd
                            didUiMutationInTurn = true
                            didSimpleLaunchInTurn = false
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
                        }

                    case .type:
                        let stepNo = totalSteps
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen) {
                        case .cancelled:
                            return
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed:
                            lastExecutedCmd = cmd
                            didUiMutationInTurn = true
                            didSimpleLaunchInTurn = false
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
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen) {
                        case .cancelled:
                            return
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            // 例如 resolve_app 找不到应用 / launch_app 失败：不算已执行，
                            // 也不能写入 lastExecutedCmd（否则下一轮会被当成“重复启动”误升级慢校验）。
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed:
                            lastExecutedCmd = cmd
                            didUiMutationInTurn = true
                            didSimpleLaunchInTurn = true
                            totalSteps += 1
                            burstSteps += 1
                            // 同轮已给出 done 时会直接完成，无需等待应用启动后的下一张截图
                            if sawDoneCmd == nil {
                                if !(await sleepCancellable(1300)) { return }
                            }
                            break executionLoop
                        }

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
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen) {
                        case .cancelled:
                            return
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed:
                            lastExecutedCmd = cmd
                            didUiMutationInTurn = true
                            let isHomePress = cmd.verb == .press
                                && cmd.keys.contains(where: { $0.lowercased() == "home" })
                            didSimpleLaunchInTurn = isHomePress
                            totalSteps += 1
                            burstSteps += 1
                            if !(await sleepCancellable(420)) { return }
                            break executionLoop
                        }
                    }
                    idx += 1
                }

                if Task.isCancelled || myGen != generation { return }
                if didUiMutationInTurn || didWaitInTurn {
                    invalidTurnStreak = 0
                    consecutiveExecutionFailures = 0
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

                // 简单的“打开 App / 打开 URL / 回桌面”已由执行桥确认成功，且模型同轮给出了 done：
                // 直接完成，不再做慢校验（避免每次打开 App 都多一轮非流式慢思考）。
                if let doneCmd = sawDoneCmd, didSimpleLaunchInTurn,
                   failedCommandsInTurn.isEmpty, ignoredCommandsInTurn.isEmpty {
                    let doneMsg = doneCmd.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let summary = doneMsg.isEmpty ? "已完成：\(goal)" : doneMsg
                    if spokenTextsInTurn.isEmpty {
                        emit(.caption(summary), gen: myGen)
                    }
                    emit(.phase(.completed(summary: summary)), gen: myGen)
                    finishStream(gen: myGen)
                    return
                }

                if !didUiMutationInTurn && !sawEscalate {
                    // 执行失败（抛错 / 非 executed 之外的真实异常）：不算 UI 变更，也不进入慢校验；
                    // 把失败原因写回记忆让模型换一种方式，连续多次失败则清晰报错结束。
                    if !failedCommandsInTurn.isEmpty {
                        consecutiveExecutionFailures += 1
                        let detail = String(
                            failedCommandsInTurn
                                .map { "\($0.raw) → \($0.message)" }
                                .joined(separator: "; ")
                                .prefix(160)
                        )
                        if consecutiveExecutionFailures >= Self.maxInvalidTurns {
                            let msg = "连续 \(consecutiveExecutionFailures) 次动作执行失败（\(detail)），任务已停止"
                            emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: msg)), gen: myGen)
                            emit(.caption(msg), gen: myGen)
                            emit(.phase(.failed(message: msg)), gen: myGen)
                            finishStream(gen: myGen)
                            return
                        }
                        emit(.step(StepLogEntry(
                            step: totalSteps,
                            kind: .warning,
                            text: "动作执行失败（\(consecutiveExecutionFailures)/\(Self.maxInvalidTurns)），已告知模型换一种方式：\(detail)"
                        )), gen: myGen)
                        memory.appendUser(
                            "[ACTION FAILED] Your previous command failed and was NOT executed: \(detail). " +
                            "Do not repeat the identical command if it is unavailable; choose a different approach " +
                            "(for example another app name, open_url with a URL scheme, or press home) to continue the task."
                        )
                        totalSteps += 1
                        continue stepLoop
                    }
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
                        "Use low-intensity thinking to inspect the latest iPhone screenshot " +
                        "(\(verifyAnnotated.pixelWidth)x\(verifyAnnotated.pixelHeight) px), verify whether the goal truly succeeded, " +
                        "and plan the next ordered milestones if not. Return JSON ONLY: " +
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

    /// 一次动作执行的结果：区分“真的执行成功”“被忽略/不支持”“抛错失败”“被取消”，
    /// 避免把抛错（如找不到应用）误当成已执行成功。
    private enum ExecutionResult {
        case executed(ActionOutcome)
        case rejected(ActionOutcome)
        case failed(String)
        case cancelled
    }

    /// 执行并记录步骤；`.unsupported` / `.ignored` 归为 `.rejected`，抛错归为 `.failed`。
    private func executeLogged(_ cmd: ActionCommand, snapshot: ScreenSnapshot?, step: Int, gen: Int) async -> ExecutionResult {
        emit(.step(StepLogEntry(step: step, kind: .action, text: cmd.raw)), gen: gen)
        do {
            let outcome = try await executor.execute(cmd, snapshot: snapshot)
            if Task.isCancelled || gen != generation { return .cancelled }
            let kind: StepLogEntry.Kind = outcome.status == .executed ? .result : .warning
            emit(.step(StepLogEntry(step: step, kind: kind, text: outcome.detail)), gen: gen)
            return outcome.status == .executed ? .executed(outcome) : .rejected(outcome)
        } catch {
            if Task.isCancelled || gen != generation { return .cancelled }
            let msg = error.localizedDescription
            emit(.step(StepLogEntry(step: step, kind: .error, text: "执行失败：\(cmd.raw) → \(msg)")), gen: gen)
            return .failed(msg)
        }
    }

    // MARK: - Instant (zero-LLM) fast path

    /// 立即执行一条即时指令。返回 true 表示任务已收尾（完成或被取消），返回 false 表示需要回落到正常模型闭环。
    private func executeInstantCommand(_ cmd: ActionCommand, goal: String, gen: Int) async -> Bool {
        if Task.isCancelled || gen != generation { return true }
        emit(.phase(.working(detail: String(goal.prefix(32)))), gen: gen)
        emit(.step(StepLogEntry(step: 0, kind: .info, text: "即时快路径：\(cmd.raw)（无需调用模型）")), gen: gen)
        emit(.step(StepLogEntry(step: 0, kind: .action, text: cmd.raw)), gen: gen)
        do {
            let outcome = try await executor.execute(cmd, snapshot: nil)
            if Task.isCancelled || gen != generation { return true }
            let kind: StepLogEntry.Kind = outcome.status == .executed ? .result : .warning
            emit(.step(StepLogEntry(step: 0, kind: kind, text: outcome.detail)), gen: gen)
            guard outcome.status == .executed else {
                emit(.step(StepLogEntry(
                    step: 0,
                    kind: .warning,
                    text: "即时快路径未完成：\(outcome.detail)（回落到模型流程）"
                )), gen: gen)
                memory.appendUser(
                    "[INSTANT ACTION NOT AVAILABLE] `\(cmd.raw)` → \(outcome.detail). " +
                    "Continue the user's goal with the normal flow: \(goal)"
                )
                return false
            }
            let summary = Self.instantSummary(for: cmd)
            emit(.caption(summary), gen: gen)
            emit(.phase(.completed(summary: summary)), gen: gen)
            finishStream(gen: gen)
            return true
        } catch {
            if Task.isCancelled || gen != generation { return true }
            if error is CancellationError { return true }
            let msg = error.localizedDescription
            emit(.step(StepLogEntry(
                step: 0,
                kind: .warning,
                text: "即时执行失败：\(cmd.raw) → \(msg)，改用模型流程"
            )), gen: gen)
            memory.appendUser(
                "[INSTANT ACTION FAILED] `\(cmd.raw)` failed: \(msg). " +
                "Continue the user's goal: \(goal)"
            )
            return false
        }
    }

    private static func instantSummary(for cmd: ActionCommand) -> String {
        switch cmd.verb {
        case .open_app:
            return "已打开\(cmd.text)"
        case .open_url:
            if cmd.text == "App-Prefs:root" { return "已打开设置" }
            return "已打开网页"
        case .press:
            switch cmd.keys.first?.lowercased() ?? "" {
            case "home": return "已回到桌面"
            case "lock": return "已锁屏"
            default: return "已完成"
            }
        case .wait:
            return "已等待 \(cmd.ms) 毫秒"
        default:
            return "已完成：\(cmd.raw)"
        }
    }

    // MARK: - Partial speech speculative step (macOS early_partial alignment)

    /// 用户还在说话（partial）时，用快模型（关闭思考）做一个可逆的准备动作试探：
    /// - 只允许一条安全动作（say / open_app / open_url / click / double_click / scroll / wait）；
    /// - 模型输出 noop、空、或被延迟到最终句的指令（type / press / drag / right_click / done）时不执行也不写记忆；
    /// - 真执行成功后才把 partial 回合写入记忆，供最终句的完整任务复用（对齐 macOS ephemeral probe 提交语义）；
    /// - 不进入慢校验、不发出任务事件，由 AppModel 决定如何展示与衔接最终句。
    func speculativePartialStep(goal: String) async -> PartialSpeculativeOutcome {
        guard instantCommandsEnabled, !running else { return PartialSpeculativeOutcome() }
        let settings = settingsProvider()
        guard settings.isConfigured else { return PartialSpeculativeOutcome() }
        if Task.isCancelled { return PartialSpeculativeOutcome() }

        let snap: ScreenSnapshot
        do {
            snap = try await screenshotSource.captureScreenshot()
        } catch {
            return PartialSpeculativeOutcome(errorMessage: error.localizedDescription)
        }
        if Task.isCancelled { return PartialSpeculativeOutcome() }

        let prompt = buildPartialSpeculativePrompt(goal: goal, snap: snap)
        var messages = memory.buildOpenAIMessages()
        messages.append(ChatMessage(
            role: .user,
            text: prompt,
            imageJPEGBase64: snap.jpegData.base64EncodedString()
        ))

        var rawOutput = ""
        var lineParser = LineActionParser()
        var commands: [ActionCommand] = []
        do {
            let llmStream = llm.streamFastAction(settings: settings, messages: messages)
            for try await chunk in llmStream {
                if Task.isCancelled { return PartialSpeculativeOutcome() }
                rawOutput += chunk
                commands.append(contentsOf: lineParser.feed(chunk))
            }
            if Task.isCancelled { return PartialSpeculativeOutcome() }
            commands.append(contentsOf: lineParser.flush())
        } catch {
            if Task.isCancelled || error is CancellationError { return PartialSpeculativeOutcome() }
            return PartialSpeculativeOutcome(raw: rawOutput, errorMessage: error.localizedDescription)
        }
        if Task.isCancelled { return PartialSpeculativeOutcome() }

        // 只取第一条安全指令；不安全/未知/无效指令一律延迟到最终句的完整任务处理。
        let safeVerbs: Set<ActionCommand.Verb> = [
            .say, .open_app, .open_url, .click, .double_click, .scroll, .wait
        ]
        guard let chosen = commands.first(where: { !$0.isOverlay && safeVerbs.contains($0.verb) }) else {
            return PartialSpeculativeOutcome(raw: rawOutput)
        }
        let rawAction = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let committedRaw = rawAction.isEmpty ? chosen.raw : rawAction

        if chosen.verb == .say {
            let text = chosen.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return PartialSpeculativeOutcome(raw: rawOutput) }
            memory.appendUser(prompt, frame: snap)
            memory.appendAssistant(committedRaw)
            return PartialSpeculativeOutcome(
                acted: true,
                command: chosen,
                raw: committedRaw,
                detail: "say",
                spokenText: text
            )
        }

        do {
            let outcome = try await executor.execute(chosen, snapshot: snap)
            // 动作一旦真正执行成功，就无法撤销：即使此时最终句已到达、任务被取消，
            // 也要把这次 partial 动作写入记忆，避免最终句重复执行同一步。
            guard outcome.status == .executed else {
                return PartialSpeculativeOutcome(
                    acted: false,
                    command: chosen,
                    raw: chosen.raw,
                    detail: outcome.detail
                )
            }
            memory.appendUser(prompt, frame: snap)
            memory.appendAssistant(committedRaw)
            if !Task.isCancelled, chosen.verb != .wait {
                // 对齐 macOS post_action_settle_ms：给 App 启动/页面切换一点时间落定。
                _ = await sleepCancellable(250)
            }
            return PartialSpeculativeOutcome(
                acted: true,
                command: chosen,
                raw: committedRaw,
                detail: outcome.detail
            )
        } catch {
            if error is CancellationError { return PartialSpeculativeOutcome() }
            return PartialSpeculativeOutcome(
                acted: false,
                command: chosen,
                raw: chosen.raw,
                detail: error.localizedDescription,
                errorMessage: error.localizedDescription
            )
        }
    }

    private func buildPartialSpeculativePrompt(goal: String, snap: ScreenSnapshot) -> String {
        "[MODE: FAST_ACTION]\n" +
            "Trigger: partial_speech (live streaming audio — user is still speaking)\n" +
            "Partial utterance so far: \(goal)\n" +
            "Screen resolution: \(snap.pixelWidth)x\(snap.pixelHeight) px.\n" +
            "Evaluate the live partial speech together with the current screen and ongoing conversation. " +
            "If an immediate response is warranted right now, emit ONLY ONE safe action " +
            "(`say \"...\"` for a timely reply, or a reversible prep action like `open_app`, `open_url`, `scroll`, `click`, `double_click`, `wait`). " +
            "Emit `noop` if the utterance is still incomplete, nothing needs action yet, or the intent is destructive/irreversible " +
            "(typing, sending, deleting, paying, changing security settings). " +
            "Never emit `done`, `type`, `press`, `drag`, or `right_click` on partial speech."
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
