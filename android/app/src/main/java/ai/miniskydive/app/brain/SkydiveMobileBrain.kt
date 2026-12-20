package ai.miniskydive.app.brain

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs

enum class BrainState {
    IDLE,
    LISTENING,
    WORKING,
    PLANNING,
    PAUSED,
}

interface ExecutorBridge {
    suspend fun captureScreen(): ScreenSnapshot?
    suspend fun executeAction(cmd: ActionCommand, snapshot: ScreenSnapshot?): Boolean
    fun onOverlayCommand(cmd: ActionCommand, snapshot: ScreenSnapshot?)
    fun onAssistantSay(text: String)
    fun onStateChanged(state: BrainState, detail: String)
    fun annotateCrosshair(snapshot: ScreenSnapshot, frameX: Float, frameY: Float): ScreenSnapshot = snapshot
    fun onExitRequested() {}
}

class SkydiveMobileBrain(
    private val bridge: ExecutorBridge,
    private val settingsProvider: () -> AgentSettings,
    private val transport: LlmTransport = OpenAICompatibleClient(),
    val memory: ConversationMemory = ConversationMemory(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private var activeJob: Job? = null
    private val liveListening = AtomicBoolean(false)
    private val runGeneration = AtomicLong(0L)
    private val isShutdown = AtomicBoolean(false)
    @Volatile
    private var earlyLaunchedIntent: String? = null

    fun isRunning(): Boolean = activeJob?.isActive == true

    fun shutdown() {
        isShutdown.set(true)
        liveListening.set(false)
        interrupt(reason = "shutdown", silent = true)
        scope.cancel(CancellationException("SkydiveMobileBrain shutdown"))
    }

    fun setLiveListening(enabled: Boolean) {
        liveListening.set(enabled)
        if (!isRunning()) {
            bridge.onStateChanged(
                if (enabled) BrainState.LISTENING else BrainState.PAUSED,
                if (enabled) "正在聆听指令…" else "已暂停"
            )
        }
    }

    fun isLiveListening(): Boolean = liveListening.get()

    /**
     * Immediate <5ms barge-in / stop: aborts in-flight HTTP stream, cancels active coroutine loop,
     * and records an explicit cancellation guard in ConversationMemory so old tasks never auto-resume.
     */
    fun interrupt(reason: String = "user_stop", silent: Boolean = false) {
        runGeneration.incrementAndGet()
        earlyLaunchedIntent = null
        val wasActive = activeJob?.isActive == true
        transport.cancelActiveCall()
        activeJob?.cancel(CancellationException("Interrupted: $reason"))
        activeJob = null
        if (wasActive) {
            memory.recordUserCancellation(reason)
        }
        if (!isShutdown.get()) {
            bridge.onStateChanged(
                if (liveListening.get()) BrainState.LISTENING else BrainState.IDLE,
                if (silent) "" else "已打断"
            )
        }
    }

    fun onVoiceSpeechDetected() {
        if (isRunning()) {
            // Immediate barge-in when user starts speaking a new command or "停下"
            interrupt(reason = "voice_barge_in", silent = true)
        }
    }

    fun onUserUtterance(rawText: String, isPartial: Boolean = false): Job? {
        if (isShutdown.get()) return null
        val text = rawText.trim()
        if (text.isEmpty()) return null

        // 0. Instant local zero-LLM exit phrase (e.g. "退出", "关闭悬浮窗")
        if (ActionParser.matchInstantExit(text)) {
            interrupt(reason = "voice_exit", silent = true)
            bridge.onExitRequested()
            return null
        }

        // 1. Instant local zero-LLM stop phrase
        if (ActionParser.matchInstantStop(text)) {
            interrupt(reason = "voice_stop")
            if (!isPartial) {
                bridge.onAssistantSay("已停止当前操作")
            }
            return null
        }

        // 2. Instant local zero-LLM ink clear
        ActionParser.matchInstantClear(text)?.let { clearCmd ->
            bridge.onOverlayCommand(clearCmd, null)
            if (!isPartial) {
                bridge.onAssistantSay("已清除屏幕标注")
            }
            return null
        }

        val settings = settingsProvider()
        if (isPartial) {
            if (!settings.earlyActionOnPartial || isRunning()) return null
            if (!qualifiesForEarlyPartialLaunch(text)) return null
            earlyLaunchedIntent = normalizeIntent(text)
            return launchGoal(text)
        }

        // Final utterance arrived: if an identical early partial task is already running, let it continue!
        val earlyNorm = earlyLaunchedIntent
        if (earlyNorm != null && isRunning() && isSameEarlyIntent(earlyNorm, normalizeIntent(text))) {
            earlyLaunchedIntent = null
            return activeJob
        }
        earlyLaunchedIntent = null

        if (isRunning()) {
            interrupt(reason = "user_new_instruction", silent = true)
        }
        return launchGoal(text)
    }

    private fun launchGoal(goal: String): Job {
        val myGen = runGeneration.incrementAndGet()
        val job = scope.launch {
            try {
                runClosedLoop(goal, myGen)
            } catch (_: CancellationException) {
                // Clean immediate barge-in exit
            } catch (e: Exception) {
                if (!coroutineContext.isActive || runGeneration.get() != myGen || isShutdown.get()) {
                    return@launch
                }
                val msg = (e.message ?: "请求失败").take(140)
                bridge.onAssistantSay("调用模型出错：$msg")
                bridge.onStateChanged(
                    if (liveListening.get()) BrainState.LISTENING else BrainState.IDLE,
                    "错误"
                )
            } finally {
                if (activeJob === coroutineContext[Job]) {
                    earlyLaunchedIntent = null
                }
            }
        }
        activeJob = job
        return job
    }

    private suspend fun runClosedLoop(goal: String, myGen: Long) {
        val settings = settingsProvider()
        if (settings.llmBaseUrl.isBlank()) {
            bridge.onAssistantSay("请先在 MiniSkydive 设置中填写模型 Base URL 与 API Key")
            bridge.onStateChanged(if (liveListening.get()) BrainState.LISTENING else BrainState.IDLE, "未配置模型")
            return
        }

        val maxSteps = settings.maxSteps.coerceIn(2, 48)
        var totalSteps = 0
        var burstSteps = 0
        var lastExecutedCmd: ActionCommand? = null
        var duplicateActionStreak = 0
        var reflectionHint = ""

        while (totalSteps < maxSteps) {
            kotlin.coroutines.coroutineContext.ensureActive()
            if (runGeneration.get() != myGen || isShutdown.get()) return
            bridge.onStateChanged(BrainState.WORKING, goal.take(32))

            val rawSnap = bridge.captureScreen()
            if (runGeneration.get() != myGen || isShutdown.get()) return
            if (rawSnap == null) {
                bridge.onAssistantSay("无法截取当前屏幕，请先开启 MiniSkydive 无障碍控屏服务")
                bridge.onStateChanged(if (liveListening.get()) BrainState.LISTENING else BrainState.IDLE, "需要无障碍权限")
                return
            }

            val promptSnap = applyCrosshairIfNeeded(rawSnap, lastExecutedCmd)
            val userTurnPrompt = buildFastStepPrompt(
                goal = goal,
                snap = promptSnap,
                stepIndex = totalSteps,
                lastCmd = lastExecutedCmd,
                planHint = reflectionHint,
            )
            memory.appendUser(userTurnPrompt, promptSnap)
            val messages = memory.buildOpenAIMessages()

            val lineParser = LineActionParser()
            val parsedCommands = mutableListOf<ActionCommand>()
            val spokenTextsInTurn = mutableSetOf<String>()

            val rawOutput = withContext(ioDispatcher) {
                transport.streamFastAction(settings, messages) { chunk ->
                    val ready = lineParser.feed(chunk)
                    for (cmd in ready) {
                        synchronized(parsedCommands) {
                            parsedCommands.add(cmd)
                        }
                        // Stream overlay annotations & short spoken replies immediately!
                        if (cmd.isOverlay) {
                            bridge.onOverlayCommand(cmd, rawSnap)
                        } else if (cmd.verb == "say" && cmd.text.isNotBlank()) {
                            synchronized(spokenTextsInTurn) {
                                if (spokenTextsInTurn.add(cmd.text)) {
                                    bridge.onAssistantSay(cmd.text)
                                }
                            }
                        }
                    }
                }
            }
            for (cmd in lineParser.flush()) {
                parsedCommands.add(cmd)
                if (cmd.isOverlay) {
                    bridge.onOverlayCommand(cmd, rawSnap)
                } else if (cmd.verb == "say" && cmd.text.isNotBlank()) {
                    if (spokenTextsInTurn.add(cmd.text)) {
                        bridge.onAssistantSay(cmd.text)
                    }
                }
            }

            kotlin.coroutines.coroutineContext.ensureActive()
            if (runGeneration.get() != myGen || isShutdown.get()) return

            if (parsedCommands.isEmpty()) {
                // Model responded with plain prose instead of DSL command -> treat as direct spoken answer
                val prose = rawOutput.trim()
                memory.appendAssistant(prose.ifBlank { "noop" })
                if (prose.isNotBlank()) {
                    bridge.onAssistantSay(prose.take(240))
                }
                break
            }

            memory.appendAssistant(parsedCommands.joinToString("\n") { it.raw })

            var didUiMutationInTurn = false
            val sawDoneCmd: ActionCommand? = parsedCommands.lastOrNull { it.verb == "done" }
            var sawEscalate = parsedCommands.any { it.verb == "escalate" }

            var idx = 0
            while (idx < parsedCommands.size) {
                kotlin.coroutines.coroutineContext.ensureActive()
                if (runGeneration.get() != myGen || isShutdown.get()) return
                val cmd = parsedCommands[idx]
                when (cmd.verb) {
                    "noop" -> {
                        // Nothing to execute
                    }
                    "say" -> {
                        // Already dispatched during stream
                    }
                    "done" -> {
                        // Tracked via sawDoneCmd across turn
                    }
                    "escalate" -> {
                        sawEscalate = true
                        break
                    }
                    "wait" -> {
                        delay(cmd.ms.toLong().coerceIn(50L, 3000L))
                    }
                    "click", "double_click", "right_click" -> {
                        if (cmd.isOverlay) {
                            idx++
                            continue
                        }
                        val sameTapSpot = lastExecutedCmd?.verb == cmd.verb &&
                            abs(lastExecutedCmd.x - cmd.x) <= 24f &&
                            abs(lastExecutedCmd.y - cmd.y) <= 24f
                        if (sameTapSpot) {
                            duplicateActionStreak++
                            if (duplicateActionStreak >= 2) {
                                sawEscalate = true
                                break
                            }
                        } else {
                            duplicateActionStreak = 0
                        }
                        if (runGeneration.get() != myGen || isShutdown.get()) return
                        bridge.executeAction(cmd, rawSnap)
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps++
                        burstSteps++

                        // Allow immediate `type` (focus-then-type pattern) in the same turn after 300ms focus settle
                        val nextVerb = parsedCommands.getOrNull(idx + 1)?.verb
                        if (nextVerb == "type") {
                            delay(300L)
                        } else {
                            delay(320L)
                            break
                        }
                    }
                    "type" -> {
                        bridge.executeAction(cmd, rawSnap)
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps++
                        burstSteps++

                        val nextCmd = parsedCommands.getOrNull(idx + 1)
                        if (nextCmd != null && nextCmd.verb == "press" &&
                            nextCmd.keys.any { it in setOf("enter", "return", "search") }
                        ) {
                            delay(160L)
                        } else {
                            delay(240L)
                            break
                        }
                    }
                    "open_app", "open_url" -> {
                        if (lastExecutedCmd?.verb == cmd.verb && lastExecutedCmd.text.equals(cmd.text, ignoreCase = true)) {
                            duplicateActionStreak++
                            if (duplicateActionStreak >= 1) {
                                // Already just launched this exact app/URL — wait for transition & reflect instead of relaunching!
                                delay(900L)
                                sawEscalate = true
                                break
                            }
                        } else {
                            duplicateActionStreak = 0
                        }
                        bridge.executeAction(cmd, rawSnap)
                        lastExecutedCmd = cmd
                        didUiMutationInTurn = true
                        totalSteps++
                        burstSteps++
                        delay(1300L)
                        break
                    }
                    "drag", "scroll", "press", "stroke", "circle", "ellipse", "move" -> {
                        if (!cmd.isOverlay) {
                            if (lastExecutedCmd?.raw == cmd.raw) {
                                duplicateActionStreak++
                                if (duplicateActionStreak >= 2) {
                                    sawEscalate = true
                                    break
                                }
                            } else {
                                duplicateActionStreak = 0
                            }
                            bridge.executeAction(cmd, rawSnap)
                            lastExecutedCmd = cmd
                            didUiMutationInTurn = true
                            totalSteps++
                            burstSteps++
                            delay(420L)
                            break
                        }
                    }
                }
                idx++
            }

            // Decide whether we are finished, continuing fast burst, or running slow reflection
            if (sawDoneCmd != null && !didUiMutationInTurn) {
                // Model observed the current screen and confirmed completion without blind unverified clicks.
                // Never let an internal `done "..."` log summary overwrite a real `say "..."` reply!
                val doneMsg = sawDoneCmd.text.trim()
                if (spokenTextsInTurn.isEmpty() && doneMsg.isNotEmpty()) {
                    bridge.onAssistantSay(doneMsg)
                }
                break
            }

            if (!didUiMutationInTurn && !sawEscalate) {
                // Pure Q&A (`say`) or pure screen drawing (`pen`/`ellipse`/`circle`/`clear`) turn -> complete!
                break
            }

            val needSlowReflection = sawEscalate || sawDoneCmd != null || burstSteps >= MAX_FAST_BURST
            if (needSlowReflection && totalSteps < maxSteps) {
                kotlin.coroutines.coroutineContext.ensureActive()
                if (runGeneration.get() != myGen || isShutdown.get()) return
                bridge.onStateChanged(BrainState.PLANNING, "正在验证执行结果…")
                val verifySnap = bridge.captureScreen() ?: rawSnap
                if (runGeneration.get() != myGen || isShutdown.get()) return
                val verifyAnnotated = applyCrosshairIfNeeded(verifySnap, lastExecutedCmd)
                val reflectPrompt = "[MODE: SLOW_REFLECT]\n" +
                    "User goal: $goal\n" +
                    "Last action: `${lastExecutedCmd?.raw ?: "none"}`.\n" +
                    "Inspect the latest phone screenshot (${verifyAnnotated.width}x${verifyAnnotated.height} px) and return JSON ONLY: " +
                    "{\"task_completed\": true/false, \"should_continue\": true/false, \"next_action_plan\": \"...\"}"

                memory.appendUser(reflectPrompt, verifyAnnotated)
                val reflectMessages = memory.buildOpenAIMessages()
                val decision = withContext(ioDispatcher) {
                    transport.reflectLowThinking(settings, reflectMessages)
                }
                memory.appendAssistant(
                    "{\"task_completed\":${decision.taskCompleted},\"should_continue\":${decision.shouldContinue}," +
                        "\"next_action_plan\":\"${decision.nextActionPlan.replace("\"", "'")}\"}"
                )

                burstSteps = 0
                if (decision.taskCompleted) {
                    if (spokenTextsInTurn.isEmpty()) {
                        val doneText = sawDoneCmd?.text?.trim().orEmpty()
                        bridge.onAssistantSay(doneText.ifEmpty { "已完成：$goal" })
                    }
                    break
                }
                if (!decision.shouldContinue) {
                    if (decision.nextActionPlan.isNotBlank()) {
                        bridge.onAssistantSay(decision.nextActionPlan)
                    }
                    break
                }
                reflectionHint = decision.nextActionPlan
            }
        }

        if (runGeneration.get() == myGen && !isShutdown.get()) {
            bridge.onStateChanged(
                if (liveListening.get()) BrainState.LISTENING else BrainState.IDLE,
                if (liveListening.get()) "正在聆听指令…" else "就绪"
            )
        }
    }

    private fun applyCrosshairIfNeeded(snap: ScreenSnapshot, lastCmd: ActionCommand?): ScreenSnapshot {
        if (lastCmd == null) return snap
        if (lastCmd.verb !in setOf("click", "double_click", "right_click")) return snap
        return try {
            bridge.annotateCrosshair(snap, lastCmd.x, lastCmd.y)
        } catch (_: Exception) {
            snap
        }
    }

    private fun buildFastStepPrompt(
        goal: String,
        snap: ScreenSnapshot,
        stepIndex: Int,
        lastCmd: ActionCommand?,
        planHint: String,
    ): String {
        val sb = StringBuilder()
        sb.append("[MODE: FAST_ACTION]\n")
        sb.append("Screen resolution: ${snap.width}x${snap.height} px.\n")
        if (stepIndex == 0 || lastCmd == null) {
            sb.append("User instruction: $goal")
        } else {
            val crossNote = if (lastCmd.verb in setOf("click", "double_click", "right_click")) {
                " (red crosshair marks last touch point)"
            } else {
                ""
            }
            sb.append("Previous action: `${lastCmd.raw}`$crossNote.\n")
            sb.append("Continue achieving user goal: $goal")
        }
        if (planHint.isNotBlank()) {
            sb.append("\nReflection hint: $planHint")
        }
        return sb.toString()
    }

    companion object {
        private const val MAX_FAST_BURST = 6
        private val EARLY_ACTION_PREFIXES = listOf(
            "打开", "启动", "切换到", "返回", "回到桌面", "回桌面", "往下滑", "向下滑", "往上滑", "向上滑",
            "open ", "launch ", "go home", "go back", "scroll down", "scroll up"
        )

        fun normalizeIntent(s: String): String =
            s.trim().lowercase().replace(Regex("[\\s。，！？,.!?…~～、\"'“”‘’]+"), "")

        fun qualifiesForEarlyPartialLaunch(partial: String): Boolean {
            val t = partial.trim()
            if (t.length < 4) return false
            val low = t.lowercase()
            return EARLY_ACTION_PREFIXES.any { low.startsWith(it) }
        }

        fun isSameEarlyIntent(earlyNorm: String, finalNorm: String): Boolean {
            if (earlyNorm == finalNorm) return true
            // e.g. partial "打开微信" -> final "打开微信吧" / "打开微信。"
            if (finalNorm.startsWith(earlyNorm) && (finalNorm.length - earlyNorm.length) <= 3) {
                val suffix = finalNorm.removePrefix(earlyNorm)
                if (suffix in setOf("吧", "啊", "呢", "呀", "哦", "呗", "please")) return true
            }
            return false
        }
    }
}
