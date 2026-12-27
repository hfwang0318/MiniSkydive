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
    /// 本次试探的模型调用指标（若使用了带指标的流式接口）。
    var metrics: LlmCallMetrics? = nil
    var screenshotSequence: Int? = nil
    var screenshotRpcMs: Double? = nil
    var screenshotDecodeMs: Double? = nil
    var durationMs: Double? = nil
    var actionRpcMs: Double? = nil
}

@MainActor
final class SkydiveBrain {
    private let screenshotSource: ScreenshotSource
    private let executor: AutomationExecutor
    private let llm: LlmService
    private let settingsProvider: () -> LlmSettings
    /// 是否启用零模型「即时快路径」（打开 App / URL、回桌面、锁屏、等待等单步简单指令）。
    private let instantCommandsEnabled: Bool
    /// 可注入的等待函数（测试用来记录等待毫秒数/避免真实 sleep）；nil 时使用 Task.sleep。
    private let sleeper: (@Sendable (Int) async -> Bool)?
    let memory: ConversationMemory

    private var activeTask: Task<Void, Never>?
    private var continuation: AsyncStream<BrainEvent>.Continuation?
    private var generation: Int = 0
    private var running = false
    /// 一次性支付确认：由 AppModel/ASR 在用户明确确认后调用，下一次 startTask 消费后复位。
    private var pendingPaymentConfirmation = false

    /// 慢校验截图（verifySnap）与对应步骤号（同时通过 `.verificationScreenshot` 事件下发落盘）。
    private(set) var lastVerifySnapshot: ScreenSnapshot?
    private(set) var lastVerifySnapshotStep: Int?
    /// 当前正在等待执行器返回的动作原文（供 AppModel 在停止/打断时显式记录取消/丢弃在途动作）。
    private(set) var inFlightActionDescription: String?

    private static let maxFastBurst = 6
    /// 模型连续只输出 iOS 不支持/被忽略指令或畸形输出时的最大重试轮数，超过后明确失败而不是假装完成
    private static let maxInvalidTurns = 3

    init(screenshotSource: ScreenshotSource,
         executor: AutomationExecutor,
         llm: LlmService,
         settingsProvider: @escaping () -> LlmSettings,
         memory: ConversationMemory = ConversationMemory(),
         instantCommandsEnabled: Bool = false,
         sleeper: (@Sendable (Int) async -> Bool)? = nil) {
        self.screenshotSource = screenshotSource
        self.executor = executor
        self.llm = llm
        self.settingsProvider = settingsProvider
        self.memory = memory
        self.instantCommandsEnabled = instantCommandsEnabled
        self.sleeper = sleeper
    }

    var isRunning: Bool { running }
    var currentGeneration: Int { generation }
    /// 是否启用快路径（含 partial 抢先执行的安全试探）；生产默认开启，测试夹具可按需关闭。
    var fastPathEnabled: Bool { instantCommandsEnabled }

    /// 用户已在语音/界面上明确确认支付/下单：一次性生效，下一次 `startTask` 消费。
    /// ASR「好/嗯」低置信度确认由上层 W3 判断，本方法只接受显式确认调用。
    func confirmPaymentOnce() {
        pendingPaymentConfirmation = true
    }

    /// 开始新任务（若正在运行会先停止并记录取消）。按序产出事件，终态（completed/failed/stopped）之后流结束。
    /// - Parameter confirmedPayment: 调用方已确认本任务允许执行支付/下单动作（默认 false，保持旧调用兼容）。
    func startTask(goal: String, confirmedPayment: Bool = false) -> AsyncStream<BrainEvent> {
        let pendingConfirmationForThisTask = pendingPaymentConfirmation
        if running || activeTask != nil {
            stop()
        }
        let paymentConfirmed = confirmedPayment
            || pendingConfirmationForThisTask
            || PaymentGuard.goalExplicitlyConfirmsPayment(goal)
        pendingPaymentConfirmation = false
        generation += 1
        let myGen = generation
        running = true
        lastVerifySnapshot = nil
        lastVerifySnapshotStep = nil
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
            await self.runLoop(goal: goal, myGen: myGen, paymentConfirmed: paymentConfirmed)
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
        pendingPaymentConfirmation = false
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

    private func runLoop(goal: String, myGen: Int, paymentConfirmed: Bool) async {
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
        /// 上一步已执行 UI 动作是否报告画面无变化/触摸可能未生效（用于重复守卫与等待策略）。
        var lastActionNoScreenChange = false
        var duplicateActionStreak = 0
        var invalidTurnStreak = 0
        var consecutiveExecutionFailures = 0
        var reflectionHint = ""
        var warnedOverlayRaw: Set<String> = []
        var warnedPaymentScreenLabels: Set<String> = []
        /// 成功的 UI 变更计数与上次慢校验时的计数（用于判断「自上次慢校验后是否有新变化」）。
        var uiMutationCounter = 0
        var hasRunReflectionBefore = false
        var uiMutationCountAtLastReflection = 0
        /// 最近一次失败的 open_app 查询与错误：模型重复同一失败命令时不再空转执行器。
        var lastFailedOpenAppQuery: String?
        var lastFailedOpenAppMessage: String?
        let riskContext = PaymentGuard.goalMentionsPaymentRisk(goal)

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

                // 每轮唯一 turnId：同一轮的模型/动作/慢校验指标合并到同一条 turns 记录。
                let turnId = "turn-\(totalSteps)-\(UUID().uuidString.prefix(8))"
                let captureStartedAt = Date()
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
                let captureFinishedAt = Date()
                if Task.isCancelled || myGen != generation { return }
                emit(.screenshot(rawSnap), gen: myGen)
                let screenshotTiming = Self.screenshotTiming(
                    startedAt: captureStartedAt,
                    finishedAt: captureFinishedAt,
                    snapshot: rawSnap
                )

                // 支付安全检查预取：与模型思考并行，命中缓存后点击前的检查不再额外增加 RPC 时延。
                let paymentPrefetchTask: Task<Void, Never>? = {
                    guard !paymentConfirmed, let inspector = executor as? PaymentRiskInspecting else { return nil }
                    return Task { await inspector.prefetchPaymentRisk(for: rawSnap) }
                }()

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
                var turnModelMetrics: LlmCallMetrics?

                let llmStream = llm.streamFastActionMeasured(settings: settings, messages: messages)
                do {
                    for try await streamEvent in llmStream {
                        if Task.isCancelled || myGen != generation { return }
                        switch streamEvent {
                        case .chunk(let chunk):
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
                        case .completed(let metrics):
                            turnModelMetrics = metrics
                        }
                    }
                } catch {
                    if Task.isCancelled || myGen != generation { return }
                    // 失败也记录本轮模型指标（真实客户端通过 lastCallMetrics 提供 error 指标）。
                    if var failedMetrics = llm.lastCallMetrics ?? turnModelMetrics {
                        if failedMetrics.error == nil { failedMetrics.error = llmErrorDescription(error) }
                        var turnMetric = TaskTurnMetric(
                            step: totalSteps,
                            screenshotSequence: rawSnap.sequence,
                            metrics: failedMetrics,
                            turnId: turnId
                        )
                        turnMetric.screenshotRpcMs = screenshotTiming.rpcMs
                        turnMetric.screenshotDecodeMs = screenshotTiming.decodeMs
                        emit(.turnMetric(turnMetric), gen: myGen)
                    }
                    throw error
                }
                if Task.isCancelled || myGen != generation { return }
                if let turnModelMetrics {
                    var turnMetric = TaskTurnMetric(
                        step: totalSteps,
                        screenshotSequence: rawSnap.sequence,
                        metrics: turnModelMetrics,
                        turnId: turnId
                    )
                    turnMetric.screenshotRpcMs = screenshotTiming.rpcMs
                    turnMetric.screenshotDecodeMs = screenshotTiming.decodeMs
                    emit(.turnMetric(turnMetric), gen: myGen)
                }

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

                // 整段输出夹带伪标签/代码围栏/提示词标记：整轮拒绝（不执行其中碰巧可解析的指令）。
                if let wrapperReason = ModelOutputValidator.malformedWrapperReason(rawOutput) {
                    invalidTurnStreak += 1
                    if invalidTurnStreak >= Self.maxInvalidTurns {
                        let msg = "模型连续 \(invalidTurnStreak) 轮输出无效内容（\(wrapperReason)），任务已停止"
                        emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: msg)), gen: myGen)
                        emit(.caption(msg), gen: myGen)
                        emit(.phase(.failed(message: msg)), gen: myGen)
                        finishStream(gen: myGen)
                        return
                    }
                    memory.appendAssistant("[malformed response rejected]")
                    emit(.step(StepLogEntry(
                        step: totalSteps,
                        kind: .warning,
                        text: "模型输出无效内容（\(wrapperReason)：夹带伪标签/包装标记），已拒绝整轮输出并要求重新输出（\(invalidTurnStreak)/\(Self.maxInvalidTurns)）"
                    )), gen: myGen)
                    memory.appendUser(
                        "[INVALID OUTPUT] Your previous response contained forbidden markup or fenced/XML tags (\(wrapperReason)) and was rejected as a whole; nothing in it was executed or shown to the user. " +
                        "Do NOT output XML/HTML tags, <system>/<think> blocks, prompt role markers, JSON, code fences, or markdown wrappers. " +
                        "Reply with ONE valid FAST_ACTION command line from the supported list, or a short plain natural-language answer only when answering the user's question."
                    )
                    totalSteps += 1
                    continue stepLoop
                }

                if parsedCommands.isEmpty {
                    // 模型没有输出任何 DSL 指令：先判定是否为正常自然语言回答；
                    // 伪标签/系统标记/代码围栏/非指令 JSON/裸指令片段/空输出一律按无效回合纠错重试。
                    let classification = ModelOutputValidator.classify(rawOutput)
                    switch classification {
                    case .prose(let prose):
                        memory.appendAssistant(prose)
                        emit(.caption(String(prose.prefix(240))), gen: myGen)
                        emit(.phase(.completed(summary: prose)), gen: myGen)
                        finishStream(gen: myGen)
                        return
                    case .empty, .malformed:
                        let reason: String
                        if case .malformed(let r) = classification {
                            reason = r
                        } else {
                            reason = "空输出"
                        }
                        invalidTurnStreak += 1
                        if invalidTurnStreak >= Self.maxInvalidTurns {
                            let msg = "模型连续 \(invalidTurnStreak) 轮输出无效内容（\(reason)），任务已停止"
                            emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: msg)), gen: myGen)
                            emit(.caption(msg), gen: myGen)
                            emit(.phase(.failed(message: msg)), gen: myGen)
                            finishStream(gen: myGen)
                            return
                        }
                        emit(.step(StepLogEntry(
                            step: totalSteps,
                            kind: .warning,
                            text: "模型输出无效内容（\(reason)），已拒绝作为完成摘要并要求重新输出（\(invalidTurnStreak)/\(Self.maxInvalidTurns)）"
                        )), gen: myGen)
                        memory.appendUser(
                            "[INVALID OUTPUT] Your previous response was rejected (\(reason)) and was NOT shown to the user or treated as task completion. " +
                            "Do NOT output XML/HTML tags, <system>/<think> blocks, prompt role markers, JSON, code fences, or bare directives. " +
                            "Reply with ONE valid FAST_ACTION command line from the supported list (click / double_click / right_click / drag / scroll / type / press enter|home|lock|unlock / open_app / open_url / wait / say / noop / done), " +
                            "or a short plain natural-language answer only when answering the user's question."
                        )
                        totalSteps += 1
                        continue stepLoop
                    }
                }

                let sawRawDoneCmd = parsedCommands.last(where: { $0.verb == .done })
                let doneTextInvalidReason: String? = sawRawDoneCmd.flatMap {
                    ModelOutputValidator.invalidCompletionTextReason($0.text)
                }
                // done 文本畸形时按非法处理：不得直接作为完成摘要/播报，也不得原样写入 assistant 记忆。
                let sawDoneCmd = doneTextInvalidReason == nil ? sawRawDoneCmd : nil
                let assistantEcho = parsedCommands.map { cmd -> String in
                    if cmd.verb == .done, ModelOutputValidator.invalidCompletionTextReason(cmd.text) != nil {
                        return "done \"[redacted]\""
                    }
                    return cmd.raw
                }.joined(separator: "\n")
                memory.appendAssistant(assistantEcho)
                for text in spokenTextsInTurn {
                    emit(.caption(text), gen: myGen)
                }

                var didUiMutationInTurn = false
                var didWaitInTurn = false
                /// 本轮成功的 UI 变更是否只包含“启动类”动作（打开 App / URL / 回桌面），用于免慢校验快速收尾
                var didSimpleLaunchInTurn = false
                var ignoredCommandsInTurn: [String] = []
                var failedCommandsInTurn: [(raw: String, message: String)] = []
                let sawNoopCmd = parsedCommands.contains(where: { $0.verb == .noop })
                var sawEscalateCommand = parsedCommands.contains(where: { $0.verb == .escalate })
                var duplicateEscalated = false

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
                        sawEscalateCommand = true
                        break executionLoop

                    case .wait:
                        // 经执行桥映射到 iCTRL wait RPC；不算 UI 变更、不 break
                        switch await executeLogged(cmd, snapshot: rawSnap, step: totalSteps, gen: myGen,
                                                   paymentConfirmed: paymentConfirmed, paymentRiskContext: riskContext,
                                                   turnId: turnId) {
                        case .cancelled:
                            return
                        case .executed:
                            didWaitInTurn = true
                            lastExecutedCmd = cmd
                            lastActionNoScreenChange = false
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
                        // 重复守卫：同一坐标/近坐标的点击第 2 次即拦截；上一步无变化时同样立即拦截。
                        if let last = lastExecutedCmd,
                           last.verb == cmd.verb,
                           abs(last.x - cmd.x) <= 24,
                           abs(last.y - cmd.y) <= 24 {
                            duplicateActionStreak += 1
                            duplicateEscalated = true
                            let noChangeNote = lastActionNoScreenChange
                                ? "；且上一步画面无变化（screen_changed=false）"
                                : ""
                            emit(.step(StepLogEntry(
                                step: totalSteps,
                                kind: .warning,
                                text: "拦截重复点击 \(cmd.raw)（与上一步 \(last.raw) 同/近坐标）\(noChangeNote)，未执行"
                            )), gen: myGen)
                            memory.appendUser(
                                "[DUPLICATE ACTION BLOCKED] You repeated `\(cmd.raw)` at the same/nearby position as the previous action `\(last.raw)`" +
                                (lastActionNoScreenChange ? " whose screen_changed=false" : "") +
                                ". It was NOT executed. Do not repeat the same tap; pick a different target/coordinate, scroll, go back, or ask the user."
                            )
                            break executionLoop
                        } else {
                            duplicateActionStreak = 0
                        }
                        if let block = await paymentGuardCheck(
                            cmd: cmd,
                            snapshot: rawSnap,
                            goal: goal,
                            paymentConfirmed: paymentConfirmed,
                            prefetch: paymentPrefetchTask,
                            warnedLabels: &warnedPaymentScreenLabels,
                            totalSteps: totalSteps,
                            gen: myGen
                        ) {
                            finishPaymentBlock(block, gen: myGen)
                            return
                        }
                        let stepNo = totalSteps
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen,
                                                   paymentConfirmed: paymentConfirmed, paymentRiskContext: riskContext,
                                                   turnId: turnId) {
                        case .cancelled:
                            return
                        case .rejected:
                            // 执行桥判定不支持/忽略：不算有效动作，交给回合收尾判定处理
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed(let outcome):
                            lastExecutedCmd = cmd
                            lastActionNoScreenChange = Self.isNoScreenChange(verb: cmd.verb, outcome: outcome)
                            recordActionFeedback(cmd: cmd, outcome: outcome)
                            clearFailedOpenAppState(&lastFailedOpenAppQuery, &lastFailedOpenAppMessage)
                            didUiMutationInTurn = true
                            didSimpleLaunchInTurn = false
                            totalSteps += 1
                            burstSteps += 1
                            uiMutationCounter += 1

                            // 允许紧跟的 type（先点输入框再输入）在同轮继续执行
                            let nextCmd = idx + 1 < parsedCommands.count ? parsedCommands[idx + 1] : nil
                            let wait = ActionWaitPolicy.decision(verb: cmd.verb, followedBy: nextCmd, outcome: outcome, didSucceed: true)
                            if !(await sleepCancellable(wait.ms)) { return }
                            if nextCmd?.verb != .type { break executionLoop }
                        }

                    case .type:
                        let stepNo = totalSteps
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen,
                                                   paymentConfirmed: paymentConfirmed, paymentRiskContext: riskContext,
                                                   turnId: turnId) {
                        case .cancelled:
                            return
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed(let outcome):
                            lastExecutedCmd = cmd
                            lastActionNoScreenChange = Self.isNoScreenChange(verb: cmd.verb, outcome: outcome)
                            recordActionFeedback(cmd: cmd, outcome: outcome)
                            clearFailedOpenAppState(&lastFailedOpenAppQuery, &lastFailedOpenAppMessage)
                            didUiMutationInTurn = true
                            didSimpleLaunchInTurn = false
                            totalSteps += 1
                            burstSteps += 1
                            uiMutationCounter += 1

                            let nextCmd = idx + 1 < parsedCommands.count ? parsedCommands[idx + 1] : nil
                            let wait = ActionWaitPolicy.decision(verb: cmd.verb, followedBy: nextCmd, outcome: outcome, didSucceed: true)
                            if !(await sleepCancellable(wait.ms)) { return }
                            let nextIsSubmitPress = nextCmd?.verb == .press
                                && (nextCmd?.keys.contains(where: { $0 == "enter" || $0 == "return" || $0 == "search" }) ?? false)
                            if !nextIsSubmitPress { break executionLoop }
                        }

                    case .open_app, .open_url:
                        // 刚启动过同一个 App/URL → 等待跳转后慢校验，而不是重复启动
                        if let last = lastExecutedCmd,
                           last.verb == cmd.verb,
                           last.text.lowercased() == cmd.text.lowercased() {
                            duplicateActionStreak += 1
                            duplicateEscalated = true
                            emit(.step(StepLogEntry(
                                step: totalSteps,
                                kind: .warning,
                                text: "拦截重复的 \(cmd.raw)（与上一步相同），等待后校验，未重复启动"
                            )), gen: myGen)
                            memory.appendUser(
                                "[DUPLICATE ACTION BLOCKED] You repeated `\(cmd.raw)` right after the same command succeeded; it was NOT executed again. Check the latest screenshot and continue from the current screen."
                            )
                            if !(await sleepCancellable(900)) { return }
                            break executionLoop
                        } else {
                            duplicateActionStreak = 0
                        }
                        // 重复同一条失败的 open_app：不再调用执行器空转，计入连续失败并按上限止损。
                        if cmd.verb == .open_app {
                            let normalizedQuery = cmd.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            if let failedQuery = lastFailedOpenAppQuery, failedQuery == normalizedQuery {
                                let carried = lastFailedOpenAppMessage ?? "找不到应用：\(cmd.text)"
                                failedCommandsInTurn.append((cmd.raw, carried + "（重复同一失败的 open_app，未再次调用执行器）"))
                                break
                            }
                        }
                        let stepNo = totalSteps
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen,
                                                   paymentConfirmed: paymentConfirmed, paymentRiskContext: riskContext,
                                                   turnId: turnId) {
                        case .cancelled:
                            return
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            // 例如 resolve_app 找不到应用 / launch_app 失败：不算已执行，
                            // 也不能写入 lastExecutedCmd（否则下一轮会被当成“重复启动”误升级慢校验）。
                            failedCommandsInTurn.append((cmd.raw, message))
                            if cmd.verb == .open_app {
                                lastFailedOpenAppQuery = cmd.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                lastFailedOpenAppMessage = message
                            }
                            break
                        case .executed(let outcome):
                            lastExecutedCmd = cmd
                            lastActionNoScreenChange = false
                            recordActionFeedback(cmd: cmd, outcome: outcome)
                            clearFailedOpenAppState(&lastFailedOpenAppQuery, &lastFailedOpenAppMessage)
                            didUiMutationInTurn = true
                            didSimpleLaunchInTurn = true
                            totalSteps += 1
                            burstSteps += 1
                            uiMutationCounter += 1
                            // 同轮已给出有效 done 时会直接完成，无需等待应用启动后的下一张截图
                            if sawDoneCmd == nil {
                                let wait = ActionWaitPolicy.decision(verb: cmd.verb, followedBy: nil, outcome: outcome, didSucceed: true)
                                if !(await sleepCancellable(wait.ms)) { return }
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
                            duplicateEscalated = true
                            emit(.step(StepLogEntry(
                                step: totalSteps,
                                kind: .warning,
                                text: "拦截重复动作 \(cmd.raw)（与上一步相同），未执行"
                            )), gen: myGen)
                            memory.appendUser(
                                "[DUPLICATE ACTION BLOCKED] You repeated `\(cmd.raw)` right after the same action; it was NOT executed. Check the latest screenshot and choose a different action."
                            )
                            break executionLoop
                        } else {
                            duplicateActionStreak = 0
                        }
                        let stepNo = totalSteps
                        switch await executeLogged(cmd, snapshot: rawSnap, step: stepNo, gen: myGen,
                                                   paymentConfirmed: paymentConfirmed, paymentRiskContext: riskContext,
                                                   turnId: turnId) {
                        case .cancelled:
                            return
                        case .rejected:
                            ignoredCommandsInTurn.append(cmd.raw)
                            break
                        case .failed(let message):
                            failedCommandsInTurn.append((cmd.raw, message))
                            break
                        case .executed(let outcome):
                            lastExecutedCmd = cmd
                            lastActionNoScreenChange = Self.isNoScreenChange(verb: cmd.verb, outcome: outcome)
                            recordActionFeedback(cmd: cmd, outcome: outcome)
                            clearFailedOpenAppState(&lastFailedOpenAppQuery, &lastFailedOpenAppMessage)
                            didUiMutationInTurn = true
                            let isHomePress = cmd.verb == .press
                                && cmd.keys.contains(where: { $0.lowercased() == "home" })
                            didSimpleLaunchInTurn = isHomePress
                            totalSteps += 1
                            burstSteps += 1
                            uiMutationCounter += 1
                            let wait = ActionWaitPolicy.decision(verb: cmd.verb, followedBy: nil, outcome: outcome, didSucceed: true)
                            if !(await sleepCancellable(wait.ms)) { return }
                            break executionLoop
                        }
                    }
                    idx += 1
                }

                if Task.isCancelled || myGen != generation { return }
                let didEscalate = sawEscalateCommand || duplicateEscalated
                if didUiMutationInTurn || didWaitInTurn {
                    invalidTurnStreak = 0
                    consecutiveExecutionFailures = 0
                }

                // typed done 文本畸形：本轮按无效输出处理，完成摘要绝不能使用伪标签/系统指令。
                if let reason = doneTextInvalidReason {
                    invalidTurnStreak += 1
                    if invalidTurnStreak >= Self.maxInvalidTurns {
                        let msg = "模型连续 \(invalidTurnStreak) 轮输出无效内容（完成摘要\(reason)），任务已停止"
                        emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: msg)), gen: myGen)
                        emit(.caption(msg), gen: myGen)
                        emit(.phase(.failed(message: msg)), gen: myGen)
                        finishStream(gen: myGen)
                        return
                    }
                    emit(.step(StepLogEntry(
                        step: totalSteps,
                        kind: .warning,
                        text: "模型 done 摘要无效（\(reason)），已拒绝作为完成摘要（\(invalidTurnStreak)/\(Self.maxInvalidTurns)）"
                    )), gen: myGen)
                    memory.appendUser(
                        "[INVALID OUTPUT] The text in your `done` command was rejected (\(reason)) and was NOT shown to the user or recorded as completion. " +
                        "Do NOT put XML/HTML tags, <system>/<think> blocks, prompt markers, JSON, or code fences in the summary. " +
                        "Reply with a valid `done \"concise plain-language summary\"` or continue with valid commands."
                    )
                    totalSteps += 1
                    if !didUiMutationInTurn && !didEscalate && failedCommandsInTurn.isEmpty {
                        continue stepLoop
                    }
                }

                // 收尾判定（对齐 Android runClosedLoop）
                if let doneCmd = sawDoneCmd, !didUiMutationInTurn, !didEscalate {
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
                if let doneCmd = sawDoneCmd, didSimpleLaunchInTurn, !didEscalate,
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

                if !didUiMutationInTurn && !didEscalate {
                    // 执行失败（抛错 / 非 executed 之外的真实异常）：不算 UI 变更，也不进入慢校验；
                    // 把失败原因与候选/安装提示写回记忆让模型换一种方式，连续多次失败则清晰报错结束。
                    if !failedCommandsInTurn.isEmpty {
                        consecutiveExecutionFailures += 1
                        let fullDetail = failedCommandsInTurn
                            .map { "\($0.raw) → \($0.message)" }
                            .joined(separator: "; ")
                        let detail = String(fullDetail.prefix(300))
                        if consecutiveExecutionFailures >= Self.maxInvalidTurns {
                            let finalText = "连续 \(consecutiveExecutionFailures) 次动作执行失败（\(String(fullDetail.prefix(240)))），任务已停止"
                            emit(.step(StepLogEntry(step: totalSteps, kind: .error, text: finalText)), gen: myGen)
                            emit(.caption(finalText), gen: myGen)
                            emit(.phase(.failed(message: finalText)), gen: myGen)
                            finishStream(gen: myGen)
                            return
                        }
                        emit(.step(StepLogEntry(
                            step: totalSteps,
                            kind: .warning,
                            text: "动作执行失败（\(consecutiveExecutionFailures)/\(Self.maxInvalidTurns)），已告知模型换一种方式：\(String(detail.prefix(220)))"
                        )), gen: myGen)
                        let failureText = failedCommandsInTurn.map(\.message).joined(separator: " | ")
                        let guidance = Self.failureGuidance(for: failureText)
                        memory.appendUser(
                            "[ACTION FAILED] Your previous command failed and was NOT executed: \(detail). " + guidance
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

                // 慢校验：区分触发原因（连续 6 步 / 重复动作 / done+UI 变更 / 模型 escalate），
                // 只有重复动作且自上次慢校验后没有新的成功 UI 变更时不再重复慢校验，直接止损。
                let triggers = SlowReflectionPolicy.triggers(
                    escalateCommand: sawEscalateCommand,
                    duplicateBlocked: duplicateEscalated,
                    doneWithUIChange: sawDoneCmd != nil && didUiMutationInTurn,
                    burstSteps: burstSteps,
                    maxFastBurst: Self.maxFastBurst
                )
                if !triggers.isEmpty && totalSteps < maxSteps {
                    let hasNewUI = !hasRunReflectionBefore || uiMutationCounter > uiMutationCountAtLastReflection
                    switch SlowReflectionPolicy.plan(
                        triggers: triggers,
                        hasRunReflectionBefore: hasRunReflectionBefore,
                        hasNewSuccessfulUIChangeSinceLastReflection: hasNewUI
                    ) {
                    case .suppressAndStop(let reason):
                        emit(.step(StepLogEntry(step: totalSteps, kind: .warning, text: "跳过重复慢校验：\(reason)")), gen: myGen)
                        emit(.caption(reason), gen: myGen)
                        emit(.phase(.failed(message: reason)), gen: myGen)
                        finishStream(gen: myGen)
                        return
                    case .run(let runTriggers):
                        if Task.isCancelled || myGen != generation { return }
                        emit(.phase(.reflecting(detail: "正在验证执行结果…")), gen: myGen)
                        let verifyCaptureStartedAt = Date()
                        let verifyCaptured: ScreenSnapshot?
                        if let captured = try? await screenshotSource.captureScreenshot() {
                            verifyCaptured = captured
                        } else {
                            verifyCaptured = nil
                        }
                        let verifyCaptureFinishedAt = Date()
                        if Task.isCancelled || myGen != generation { return }
                        let verifySnap = verifyCaptured ?? rawSnap
                        // 慢校验帧（verifySnap）及其序号保留在属性中，同时通过独立事件下发给 AppModel
                        // 以 role=verification 落盘（不当作普通决策帧，也不改变原有 latestScreenshot 语义）。
                        lastVerifySnapshot = verifySnap
                        lastVerifySnapshotStep = totalSteps
                        if let verifyCaptured {
                            emit(.verificationScreenshot(verifyCaptured), gen: myGen)
                        }
                        let verifyTiming = verifyCaptured.map {
                            Self.screenshotTiming(startedAt: verifyCaptureStartedAt,
                                                  finishedAt: verifyCaptureFinishedAt,
                                                  snapshot: $0)
                        }
                        let verifyAnnotated = applyCrosshairIfNeeded(verifySnap, lastCmd: lastExecutedCmd)
                        let reflectPrompt = "[MODE: SLOW_REFLECT]\n" +
                            "\(SlowReflectionPolicy.promptTriggerLine(triggers: runTriggers))\n" +
                            "User goal: \(goal)\n" +
                            "Last action: `\(lastExecutedCmd?.raw ?? "none")`.\n" +
                            "Use low-intensity thinking to inspect the latest iPhone screenshot " +
                            "(\(verifyAnnotated.pixelWidth)x\(verifyAnnotated.pixelHeight) px), verify whether the goal truly succeeded, " +
                            "and plan the next ordered milestones if not. Return JSON ONLY: " +
                            "{\"task_completed\": true/false, \"should_continue\": true/false, \"next_action_plan\": \"...\"}"
                        memory.appendUser(reflectPrompt, frame: verifyAnnotated)
                        let reflectMessages = memory.buildOpenAIMessages()
                        let reflectTriggerText = runTriggers.map(\.rawValue).joined(separator: ",")
                        let reflectStartedAt = Date()
                        let reflectDecision: ReflectionDecision
                        let reflectMetrics: LlmCallMetrics
                        do {
                            let result = try await llm.reflectMeasured(settings: settings, messages: reflectMessages)
                            reflectDecision = result.0
                            reflectMetrics = result.1
                        } catch {
                            if Task.isCancelled || myGen != generation { return }
                            let endedAt = Date()
                            var failedMetric = TaskTurnMetric()
                            failedMetric.turnId = "reflect-\(totalSteps)-\(UUID().uuidString.prefix(8))"
                            failedMetric.step = totalSteps
                            failedMetric.screenshotSequence = verifyCaptured?.sequence
                            failedMetric.callMode = LlmCallMode.slowReflect.rawValue
                            failedMetric.model = settings.model
                            failedMetric.requestStartAt = reflectStartedAt
                            failedMetric.streamEndAt = endedAt
                            let elapsedMs = max(0, endedAt.timeIntervalSince(reflectStartedAt) * 1000)
                            failedMetric.totalMs = elapsedMs
                            failedMetric.reflectMs = elapsedMs
                            failedMetric.reflectTrigger = reflectTriggerText
                            failedMetric.screenshotRpcMs = verifyTiming?.rpcMs
                            failedMetric.screenshotDecodeMs = verifyTiming?.decodeMs
                            failedMetric.error = llm.lastCallMetrics?.error ?? error.localizedDescription
                            emit(.turnMetric(failedMetric), gen: myGen)
                            throw error
                        }
                        let decision = reflectDecision
                        if Task.isCancelled || myGen != generation { return }
                        var reflectTurn = TaskTurnMetric(
                            step: totalSteps,
                            screenshotSequence: verifyCaptured?.sequence,
                            metrics: reflectMetrics,
                            turnId: "reflect-\(totalSteps)-\(UUID().uuidString.prefix(8))"
                        )
                        reflectTurn.reflectMs = reflectMetrics.totalMs
                            ?? max(0, Date().timeIntervalSince(reflectStartedAt) * 1000)
                        reflectTurn.reflectDecision = Self.reflectDecisionLabel(decision)
                        reflectTurn.reflectNextActionPlan = String(decision.nextActionPlan.prefix(300))
                        reflectTurn.reflectTrigger = reflectTriggerText
                        reflectTurn.screenshotRpcMs = verifyTiming?.rpcMs
                        reflectTurn.screenshotDecodeMs = verifyTiming?.decodeMs
                        emit(.turnMetric(reflectTurn), gen: myGen)
                        let planEscaped = decision.nextActionPlan.replacingOccurrences(of: "\"", with: "'")
                        memory.appendAssistant(
                            "{\"task_completed\":\(decision.taskCompleted),\"should_continue\":\(decision.shouldContinue)," +
                            "\"next_action_plan\":\"\(planEscaped)\"}"
                        )
                        burstSteps = 0
                        hasRunReflectionBefore = true
                        uiMutationCountAtLastReflection = uiMutationCounter
                        emit(.step(StepLogEntry(
                            step: totalSteps,
                            kind: .info,
                            text: SlowReflectionPolicy.logSummary(triggers: runTriggers, decision: decision)
                        )), gen: myGen)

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

    private struct PaymentBlock {
        let stepText: String
        let caption: String
        let memoryText: String
        let failureMessage: String
    }

    /// 点击前的闭环层支付闸门：只有 executor 支持 `PaymentRiskInspecting` 时做界面检查；
    /// 返回非 nil 表示已拦截（调用方负责 emit/落失败并结束任务，不调用 tap RPC）。
    private func paymentGuardCheck(cmd: ActionCommand,
                                   snapshot: ScreenSnapshot,
                                   goal: String,
                                   paymentConfirmed: Bool,
                                   prefetch: Task<Void, Never>?,
                                   warnedLabels: inout Set<String>,
                                   totalSteps: Int,
                                   gen: Int) async -> PaymentBlock? {
        guard !paymentConfirmed, let inspector = executor as? PaymentRiskInspecting else { return nil }
        if let prefetch { await prefetch.value }
        let inspection = await inspector.inspectPaymentRisk(atPixelX: cmd.x, pixelY: cmd.y, snapshot: snapshot)
        if let match = inspection.underPoint {
            let label = match.label
            emit(.step(StepLogEntry(
                step: totalSteps,
                kind: .warning,
                text: "检测到敏感支付/下单按钮「\(label)」，已拦截点击（未执行），等待用户明确确认"
            )), gen: gen)
            return PaymentBlock(
                stepText: "检测到敏感支付/下单按钮「\(label)」，已拦截点击（未执行）",
                caption: PaymentGuard.blockedUserCaption(label: label),
                memoryText: PaymentGuard.blockedModelInstruction(label: label),
                failureMessage: PaymentGuard.blockedFailureMessage(label: label)
            )
        }
        if inspection.status == .unknown, PaymentGuard.goalMentionsPaymentRisk(goal) {
            let why = inspection.reason ?? "page_source 不可用"
            emit(.step(StepLogEntry(
                step: totalSteps,
                kind: .warning,
                text: "支付安全检查不可用（\(why)），已按支付风险保守拦截点击（未执行）"
            )), gen: gen)
            return PaymentBlock(
                stepText: "支付安全检查不可用：\(why)",
                caption: "无法确认该位置是否为支付按钮，已暂停操作，请确认后再试",
                memoryText: PaymentGuard.blockedModelInstruction(label: "未知目标（无法读取界面）"),
                failureMessage: "无法确认点击目标是否为支付/下单按钮（\(why)），已按支付风险保守拦截；请先向用户确认后再操作"
            )
        }
        if inspection.status == .inspected, !inspection.visibleSensitiveLabels.isEmpty {
            let key = inspection.visibleSensitiveLabels.joined(separator: "|")
            if warnedLabels.insert(key).inserted {
                let labels = inspection.visibleSensitiveLabels.joined(separator: " / ")
                emit(.step(StepLogEntry(
                    step: totalSteps,
                    kind: .info,
                    text: "支付安全提示：画面含支付/下单按钮（\(labels)），未获用户明确确认前不会点击"
                )), gen: gen)
                memory.appendUser(PaymentGuard.riskContextModelInstruction(visibleLabels: inspection.visibleSensitiveLabels))
            }
        }
        return nil
    }

    private func finishPaymentBlock(_ block: PaymentBlock, gen: Int) {
        memory.appendUser(block.memoryText)
        emit(.caption(block.caption), gen: gen)
        emit(.phase(.failed(message: block.failureMessage)), gen: gen)
        finishStream(gen: gen)
    }

    private static func isNoScreenChange(verb: ActionCommand.Verb, outcome: ActionOutcome) -> Bool {
        switch verb {
        case .click, .double_click, .right_click, .drag, .scroll, .type, .press:
            return outcome.settle?.screenChanged == false || outcome.touchMayBeDropped == true
        default:
            return false
        }
    }

    /// 把动作反馈里的异常信号写进模型可见记忆（普通成功不写，避免提示膨胀）。
    private func recordActionFeedback(cmd: ActionCommand, outcome: ActionOutcome) {
        let isUiAction: Bool = {
            switch cmd.verb {
            case .click, .double_click, .right_click, .drag, .scroll, .type, .press: return true
            default: return false
            }
        }()
        var lines: [String] = []
        var notable = false
        if isUiAction, let settle = outcome.settle {
            if settle.screenChanged == false {
                let waited = settle.waitedMs.map { "\($0)ms" } ?? "unknown"
                notable = true
                lines.append("screen_changed=false (waited_ms=\(waited)): the screen did NOT change after `\(cmd.raw)`. " +
                             "Do NOT repeat the same coordinate or the same action; re-check the target on the latest screenshot, " +
                             "then try a different control/coordinate, scroll, or go back.")
            }
            if settle.stable == false {
                let waited = settle.waitedMs.map { "\($0)ms" } ?? "unknown"
                notable = true
                lines.append("stable=false (waited_ms=\(waited)): the screen was still changing/loading after `\(cmd.raw)`; " +
                             "verify the latest screenshot before acting.")
            }
        }
        if outcome.pageCheck?.samePage == false {
            notable = true
            lines.append("page_check.same_page=false: this action landed on a screen that had ALREADY changed before it " +
                         "(it may have hit an unexpected control). Verify the current screen before continuing.")
        }
        if outcome.touchMayBeDropped == true {
            notable = true
            lines.append("touch_may_be_dropped=true: the system may have dropped the synthesized touch. " +
                         "Do not retry blindly; check the screen and consider another approach.")
        }
        if let app = outcome.appSwitchedTo, !app.isEmpty {
            notable = true
            lines.append("The action switched to another app (\(app)); check what is in front before continuing.")
        }
        if notable, let hint = outcome.hint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            lines.append("iCTRL hint: \(String(hint.prefix(160)))")
        }
        guard notable, !lines.isEmpty else { return }
        memory.appendUser("[ACTION FEEDBACK] " + lines.joined(separator: " "))
    }

    private func clearFailedOpenAppState(_ query: inout String?, _ message: inout String?) {
        query = nil
        message = nil
    }

    private static func failureGuidance(for failureText: String) -> String {
        let lower = failureText.lowercased()
        let isLaunchFailure = failureText.contains("无法启动应用")
            || failureText.contains("可能未安装")
            || lower.contains("app_launch_failed")
            || lower.contains("not installed")
            || lower.contains("could not activate")
        if isLaunchFailure {
            return "The app was resolved but launch failed (likely not installed). Tell the user it is not installed, " +
                "or choose a different app/solution. Do NOT repeat the same open_app and do NOT waste turns with wait/home guessing icons."
        }
        if failureText.contains("找不到应用") || lower.contains("app_not_resolved") {
            return "The app could not be resolved (candidates, if any, are listed in the error above). " +
                "Choose the correct full app name or tell the user it is unavailable; do NOT repeat the identical open_app " +
                "and do NOT waste turns with wait/home guessing icons on the Home Screen."
        }
        return "Do not repeat the identical command if it is unavailable; choose a different approach " +
            "(for example another app name, open_url with a URL scheme, or press home) to continue the task."
    }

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
    /// 同时把动作 RPC 起止耗时 / settle / page_check 作为指标合并到当前轮记录。
    private func executeLogged(_ cmd: ActionCommand,
                               snapshot: ScreenSnapshot?,
                               step: Int,
                               gen: Int,
                               paymentConfirmed: Bool = false,
                               paymentRiskContext: Bool = false,
                               turnId: String? = nil) async -> ExecutionResult {
        emit(.step(StepLogEntry(step: step, kind: .action, text: cmd.raw)), gen: gen)
        var execCmd = cmd
        execCmd.paymentConfirmed = paymentConfirmed
        execCmd.paymentRiskContext = paymentRiskContext
        let rpcStartedAt = Date()
        inFlightActionDescription = cmd.raw
        defer { inFlightActionDescription = nil }
        do {
            let outcome = try await executor.execute(execCmd, snapshot: snapshot)
            let rpcEndedAt = Date()
            if Task.isCancelled || gen != generation { return .cancelled }
            let kind: StepLogEntry.Kind = outcome.status == .executed ? .result : .warning
            emit(.step(StepLogEntry(step: step, kind: kind, text: outcome.detail)), gen: gen)
            var metric = TaskTurnMetric()
            metric.turnId = turnId
            metric.step = step
            metric.screenshotSequence = snapshot?.sequence
            metric.actionRaw = cmd.raw
            metric.actionRpcStartAt = rpcStartedAt
            metric.actionRpcEndAt = rpcEndedAt
            metric.actionRpcMs = max(0, rpcEndedAt.timeIntervalSince(rpcStartedAt) * 1000)
            metric.settleMs = outcome.settle?.waitedMs.map(Double.init)
            metric.settleChanged = outcome.settle?.screenChanged
            metric.settleStable = outcome.settle?.stable
            metric.samePage = outcome.pageCheck?.samePage
            emit(.turnMetric(metric), gen: gen)
            return outcome.status == .executed ? .executed(outcome) : .rejected(outcome)
        } catch {
            let rpcEndedAt = Date()
            if Task.isCancelled || gen != generation { return .cancelled }
            let msg = error.localizedDescription
            emit(.step(StepLogEntry(step: step, kind: .error, text: "执行失败：\(cmd.raw) → \(msg)")), gen: gen)
            var metric = TaskTurnMetric()
            metric.turnId = turnId
            metric.step = step
            metric.screenshotSequence = snapshot?.sequence
            metric.actionRaw = cmd.raw
            metric.actionRpcStartAt = rpcStartedAt
            metric.actionRpcEndAt = rpcEndedAt
            metric.actionRpcMs = max(0, rpcEndedAt.timeIntervalSince(rpcStartedAt) * 1000)
            metric.error = msg
            emit(.turnMetric(metric), gen: gen)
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
        let instantTurnId = "instant-0-\(UUID().uuidString.prefix(8))"
        let rpcStartedAt = Date()
        inFlightActionDescription = cmd.raw
        defer { inFlightActionDescription = nil }
        do {
            let outcome = try await executor.execute(cmd, snapshot: nil)
            let rpcEndedAt = Date()
            if Task.isCancelled || gen != generation { return true }
            let kind: StepLogEntry.Kind = outcome.status == .executed ? .result : .warning
            emit(.step(StepLogEntry(step: 0, kind: kind, text: outcome.detail)), gen: gen)
            var metric = TaskTurnMetric()
            metric.turnId = instantTurnId
            metric.step = 0
            metric.actionRaw = cmd.raw
            metric.actionRpcStartAt = rpcStartedAt
            metric.actionRpcEndAt = rpcEndedAt
            metric.actionRpcMs = max(0, rpcEndedAt.timeIntervalSince(rpcStartedAt) * 1000)
            metric.settleMs = outcome.settle?.waitedMs.map(Double.init)
            metric.settleChanged = outcome.settle?.screenChanged
            metric.settleStable = outcome.settle?.stable
            metric.samePage = outcome.pageCheck?.samePage
            emit(.turnMetric(metric), gen: gen)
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
            let rpcEndedAt = Date()
            if Task.isCancelled || gen != generation { return true }
            if error is CancellationError { return true }
            let msg = error.localizedDescription
            var metric = TaskTurnMetric()
            metric.turnId = instantTurnId
            metric.step = 0
            metric.actionRaw = cmd.raw
            metric.actionRpcStartAt = rpcStartedAt
            metric.actionRpcEndAt = rpcEndedAt
            metric.actionRpcMs = max(0, rpcEndedAt.timeIntervalSince(rpcStartedAt) * 1000)
            metric.error = msg
            emit(.turnMetric(metric), gen: gen)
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
        let startedAt = Date()

        let captureStartedAt = Date()
        let snap: ScreenSnapshot
        do {
            snap = try await screenshotSource.captureScreenshot()
        } catch {
            return PartialSpeculativeOutcome(
                errorMessage: error.localizedDescription,
                durationMs: max(0, Date().timeIntervalSince(startedAt) * 1000)
            )
        }
        let captureFinishedAt = Date()
        if Task.isCancelled { return PartialSpeculativeOutcome() }
        let timing = Self.screenshotTiming(startedAt: captureStartedAt, finishedAt: captureFinishedAt, snapshot: snap)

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
        var metrics: LlmCallMetrics?
        do {
            let llmStream = llm.streamFastActionMeasured(settings: settings, messages: messages)
            for try await streamEvent in llmStream {
                if Task.isCancelled { return PartialSpeculativeOutcome() }
                switch streamEvent {
                case .chunk(let chunk):
                    rawOutput += chunk
                    commands.append(contentsOf: lineParser.feed(chunk))
                case .completed(let completed):
                    metrics = completed
                }
            }
            if Task.isCancelled { return PartialSpeculativeOutcome() }
            commands.append(contentsOf: lineParser.flush())
        } catch {
            if Task.isCancelled || error is CancellationError { return PartialSpeculativeOutcome() }
            let failedMetrics = llm.lastCallMetrics ?? metrics
            return PartialSpeculativeOutcome(
                raw: rawOutput,
                errorMessage: error.localizedDescription,
                metrics: failedMetrics,
                screenshotSequence: snap.sequence,
                screenshotRpcMs: timing.rpcMs,
                screenshotDecodeMs: timing.decodeMs,
                durationMs: max(0, Date().timeIntervalSince(startedAt) * 1000)
            )
        }
        if Task.isCancelled { return PartialSpeculativeOutcome() }
        let elapsedMs = max(0, Date().timeIntervalSince(startedAt) * 1000)

        func outcome(acted: Bool,
                     command: ActionCommand? = nil,
                     raw: String,
                     detail: String = "",
                     spokenText: String? = nil,
                     errorMessage: String? = nil) -> PartialSpeculativeOutcome {
            PartialSpeculativeOutcome(
                acted: acted,
                command: command,
                raw: raw,
                detail: detail,
                spokenText: spokenText,
                errorMessage: errorMessage,
                metrics: metrics ?? llm.lastCallMetrics,
                screenshotSequence: snap.sequence,
                screenshotRpcMs: timing.rpcMs,
                screenshotDecodeMs: timing.decodeMs,
                durationMs: max(0, Date().timeIntervalSince(startedAt) * 1000)
            )
        }

        // 只取第一条安全指令；不安全/未知/无效指令一律延迟到最终句的完整任务处理。
        let safeVerbs: Set<ActionCommand.Verb> = [
            .say, .open_app, .open_url, .click, .double_click, .scroll, .wait
        ]
        guard let chosen = commands.first(where: { !$0.isOverlay && safeVerbs.contains($0.verb) }) else {
            return outcome(acted: false, raw: rawOutput, detail: "noop", errorMessage: nil)
        }
        let rawAction = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let committedRaw = rawAction.isEmpty ? chosen.raw : rawAction

        if chosen.verb == .say {
            let text = chosen.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return outcome(acted: false, raw: rawOutput, detail: "noop")
            }
            memory.appendUser(prompt, frame: snap)
            memory.appendAssistant(committedRaw)
            return outcome(acted: true, command: chosen, raw: committedRaw, detail: "say", spokenText: text)
        }

        // partial 阶段没有用户明确确认：点在支付/下单控件上同样必须拦截，不执行也不写记忆。
        if chosen.verb == .click || chosen.verb == .double_click {
            if let inspector = executor as? PaymentRiskInspecting {
                let inspection = await inspector.inspectPaymentRisk(atPixelX: chosen.x, pixelY: chosen.y, snapshot: snap)
                if let match = inspection.underPoint {
                    let message = PaymentGuard.blockedMessage(label: match.label)
                    return outcome(acted: false, command: chosen, raw: chosen.raw,
                                   detail: message, errorMessage: message)
                }
                if inspection.status == .unknown, PaymentGuard.goalMentionsPaymentRisk(goal) {
                    let why = inspection.reason ?? "page_source 不可用"
                    let message = "无法确认点击目标是否为支付/下单按钮（\(why)），已按支付风险保守拦截"
                    return outcome(acted: false, command: chosen, raw: chosen.raw,
                                   detail: message, errorMessage: message)
                }
            }
        }

        do {
            var execCmd = chosen
            execCmd.paymentConfirmed = false
            execCmd.paymentRiskContext = PaymentGuard.goalMentionsPaymentRisk(goal)
            let actionStartedAt = Date()
            inFlightActionDescription = chosen.raw
            defer { inFlightActionDescription = nil }
            let actionOutcome = try await executor.execute(execCmd, snapshot: snap)
            let actionEndedAt = Date()
            var finalized = outcome(acted: false, command: chosen, raw: chosen.raw, detail: actionOutcome.detail)
            finalized.durationMs = elapsedMs
            finalized.actionRpcMs = max(0, actionEndedAt.timeIntervalSince(actionStartedAt) * 1000)
            // 动作一旦真正执行成功，就无法撤销：即使此时最终句已到达、任务被取消，
            // 也要把这次 partial 动作写入记忆，避免最终句重复执行同一步。
            guard actionOutcome.status == .executed else {
                finalized.acted = false
                finalized.raw = chosen.raw
                finalized.durationMs = max(0, Date().timeIntervalSince(startedAt) * 1000)
                return finalized
            }
            memory.appendUser(prompt, frame: snap)
            memory.appendAssistant(committedRaw)
            if !Task.isCancelled, chosen.verb != .wait {
                // 有 settle 稳定反馈时缩短；否则保持旧 250ms 安全等待。
                let decision = ActionWaitPolicy.partialDecision(outcome: actionOutcome)
                _ = await sleepCancellable(decision.ms)
            }
            return outcome(acted: true, command: chosen, raw: committedRaw, detail: actionOutcome.detail)
        } catch {
            if error is CancellationError { return PartialSpeculativeOutcome() }
            return outcome(acted: false, command: chosen, raw: chosen.raw,
                           detail: error.localizedDescription, errorMessage: error.localizedDescription)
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

    private static func screenshotTiming(startedAt: Date,
                                         finishedAt: Date,
                                         snapshot: ScreenSnapshot) -> (rpcMs: Double, decodeMs: Double?) {
        if let rpcCompletedAt = snapshot.rpcCompletedAt {
            let rpcMs = max(0, rpcCompletedAt.timeIntervalSince(startedAt) * 1000)
            let decodeMs = max(0, snapshot.capturedAt.timeIntervalSince(rpcCompletedAt) * 1000)
            return (rpcMs, decodeMs)
        }
        let totalMs = max(0, finishedAt.timeIntervalSince(startedAt) * 1000)
        return (totalMs, nil)
    }

    private static func reflectDecisionLabel(_ decision: ReflectionDecision) -> String {
        if decision.taskCompleted { return "task_completed" }
        if !decision.shouldContinue { return "stop" }
        return "continue"
    }

    private func sleepCancellable(_ ms: Int) async -> Bool {
        if ms <= 0 { return !Task.isCancelled }
        if let sleeper {
            let ok = await sleeper(ms)
            return ok && !Task.isCancelled
        }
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
