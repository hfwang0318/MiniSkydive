package ai.miniskydive.app

import ai.miniskydive.app.brain.ActionCommand
import ai.miniskydive.app.brain.ActionParser
import ai.miniskydive.app.brain.AgentSettings
import ai.miniskydive.app.brain.AppPreferences
import ai.miniskydive.app.brain.BrainState
import ai.miniskydive.app.brain.ConversationMemory
import ai.miniskydive.app.brain.CoordinateMapper
import ai.miniskydive.app.brain.ExecutorBridge
import ai.miniskydive.app.brain.LineActionParser
import ai.miniskydive.app.brain.LlmTransport
import ai.miniskydive.app.brain.OpenAICompatibleClient
import ai.miniskydive.app.brain.ReflectionDecision
import ai.miniskydive.app.brain.ScreenSnapshot
import ai.miniskydive.app.brain.SkydiveMobileBrain
import ai.miniskydive.app.service.VoiceInputController
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.OutputStreamWriter
import java.net.ServerSocket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class SkydiveMobileBrainTest {

    @Test
    fun testStreamingLineActionParserAndInstantIntents() {
        assertTrue(ActionParser.matchInstantStop("停一下！"))
        assertTrue(ActionParser.matchInstantStop("Cancel"))
        assertFalse(ActionParser.matchInstantStop("帮我暂停音乐播放器的歌"))

        val clearCmd = ActionParser.matchInstantClear("帮我把画擦掉")
        assertNotNull(clearCmd)
        assertEquals("clear", clearCmd!!.verb)
        assertTrue(clearCmd.isOverlay)

        val stream = LineActionParser()
        val c1 = stream.feed("open_app \"微")
        assertTrue(c1.isEmpty())
        val c2 = stream.feed("信\"\nclick 288 640\ntype \"你好 MiniSkydive\"\n")
        assertEquals(3, c2.size)
        assertEquals("open_app", c2[0].verb)
        assertEquals("微信", c2[0].text)
        assertEquals("click", c2[1].verb)
        assertEquals(288f, c2[1].x, 0.01f)
        assertEquals(640f, c2[1].y, 0.01f)
        assertEquals("type", c2[2].verb)
        assertEquals("你好 MiniSkydive", c2[2].text)

        val c3 = stream.feed("ellipse 300 500 90 60 0 color=coral width=5 ttl=8000")
        assertTrue(c3.isEmpty())
        val c4 = stream.flush()
        assertEquals(1, c4.size)
        assertEquals("pen", c4[0].verb)
        assertTrue(c4[0].isOverlay)
        assertEquals("coral", c4[0].color)
        assertTrue(c4[0].points.size >= 30)
    }

    @Test
    fun testCoordinateMapperPortraitLandscapeAndSafeScroll() {
        val (px, py) = CoordinateMapper.toPhysical(
            x = 288f,
            y = 640f,
            frameW = 576,
            frameH = 1280,
            physW = 1080,
            physH = 2400,
        )
        assertEquals(539.5f, px, 1.0f)
        assertEquals(1199.5f, py, 1.0f)

        // Landscape screenshot while cached physical size was still portrait -> auto-aligns to 2400x1080
        val (lx, ly) = CoordinateMapper.toPhysical(
            x = 640f,
            y = 288f,
            frameW = 1280,
            frameH = 576,
            physW = 1080,
            physH = 2400,
        )
        assertEquals(1199.5f, lx, 1.0f)
        assertEquals(539.5f, ly, 1.0f)

        // Scroll down content (`dy = -5`) => finger swipes UP (`endY < startY`), clamped away from edges
        val swipe = CoordinateMapper.computeNaturalScrollSwipe(
            anchorPhysX = 10f,
            anchorPhysY = 1200f,
            dx = 0,
            dy = -5,
            physW = 1080,
            physH = 2400,
        )
        assertTrue(swipe.startX >= 1080f * 0.12f)
        assertTrue(swipe.endY < swipe.startY)
        assertTrue(swipe.endY >= 2400f * 0.10f)
    }

    @Test
    fun testConversationMemoryCompactionAndImageRetention() {
        val mem = ConversationMemory(maxTurnsBeforeCompaction = 8, keepRecentImages = 2)
        for (i in 1..10) {
            val snap = ScreenSnapshot(
                jpegBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), i.toByte(), 0xFF.toByte(), 0xD9.toByte()),
                width = 576,
                height = 1280,
                physWidth = 1080,
                physHeight = 2400,
                seq = i,
            )
            mem.appendUser("Step $i", snap)
            mem.appendAssistant("click 100 ${i * 20}")
        }
        assertTrue(mem.archivedCount() > 0)
        mem.recordUserCancellation("voice_stop")

        val msgs = mem.buildOpenAIMessages()
        var imageCount = 0
        var sawArchived = false
        var sawStopGuard = false
        for (idx in 0 until msgs.length()) {
            val m = msgs.getJSONObject(idx)
            val content = m.get("content")
            if (content is String) {
                if (content.contains("[ARCHIVED PHONE MEMORY SUMMARY]")) sawArchived = true
                if (content.contains("[USER STOPPED TASK")) sawStopGuard = true
            } else if (content is JSONArray) {
                for (j in 0 until content.length()) {
                    if (content.getJSONObject(j).optString("type") == "image_url") {
                        imageCount++
                    }
                }
            }
        }
        assertEquals(2, imageCount)
        assertTrue(sawArchived)
        assertTrue(sawStopGuard)
    }

    @Test
    fun testWavEncodingUrlResolutionAndLiveSseCancel() {
        assertEquals("my-vision-model", AppPreferences.sanitizeAsciiField("my–vision—model\u200B"))
        assertEquals(
            "Model not found",
            OpenAICompatibleClient.formatHttpError(400, "{\"error\":{\"message\":\"Model not found\"}}")
        )
        assertEquals(
            "https://api.example.com/v1/chat/completions",
            OpenAICompatibleClient.resolveChatCompletionsUrl("https://api.example.com")
        )
        assertEquals(
            "https://api.openai.com/v1/chat/completions",
            OpenAICompatibleClient.resolveChatCompletionsUrl("https://api.openai.com/v1/")
        )

        val pcm = VoiceInputController.floatsToPcm16Le(floatArrayOf(0f, 0.5f, -0.5f, 1.0f))
        assertEquals(8, pcm.size)
        val wav = OpenAICompatibleClient.buildWavBytes(pcm, sampleRate = 16000, channels = 1)
        assertEquals(44 + 8, wav.size)
        assertEquals("RIFF", String(wav, 0, 4, Charsets.US_ASCII))
        assertEquals("WAVE", String(wav, 8, 4, Charsets.US_ASCII))
        val sr = ByteBuffer.wrap(wav, 24, 4).order(ByteOrder.LITTLE_ENDIAN).int
        assertEquals(16000, sr)

        val ref = OpenAICompatibleClient.parseReflectionJson(
            "```json\n{\"task_completed\": true, \"should_continue\": true, \"next_action_plan\": \"done\"}\n```"
        )
        assertTrue(ref.taskCompleted)
        assertFalse(ref.shouldContinue)

        // Real TCP SSE stream + mid-stream cancelActiveCall() abort verification
        val firstChunkLatch = CountDownLatch(1)
        val holdStreamLatch = CountDownLatch(1)
        ServerSocket(0).use { server ->
            val port = server.localPort
            val serverThread = Thread {
                try {
                    server.accept().use { sock ->
                        val reader = sock.getInputStream().bufferedReader()
                        while (true) {
                            val line = reader.readLine() ?: break
                            if (line.isEmpty()) break
                        }
                        val out = OutputStreamWriter(sock.getOutputStream(), Charsets.UTF_8)
                        out.write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n")
                        out.write("data: {\"choices\":[{\"delta\":{\"content\":\"open_app \\\"微信\\\"\\n\"}}]}\n\n")
                        out.flush()
                        holdStreamLatch.await(3, TimeUnit.SECONDS)
                    }
                } catch (_: Exception) {
                }
            }
            serverThread.start()

            val client = OpenAICompatibleClient()
            val chunks = mutableListOf<String>()
            val canceller = Thread {
                if (firstChunkLatch.await(2, TimeUnit.SECONDS)) {
                    client.cancelActiveCall()
                    holdStreamLatch.countDown()
                }
            }
            canceller.start()

            var aborted = false
            try {
                client.streamFastAction(
                    AgentSettings(llmBaseUrl = "http://127.0.0.1:$port/v1", llmModel = "test-vlm", llmApiKey = "test"),
                    JSONArray()
                ) { piece ->
                    chunks.add(piece)
                    firstChunkLatch.countDown()
                }
            } catch (_: Exception) {
                aborted = true
            }
            assertTrue(chunks.joinToString("").contains("open_app \"微信\""))
            assertTrue(aborted)
        }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun testClosedLoopExecutionPrematureDoneGuardAndVoiceStop() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val executed = mutableListOf<String>()
        val overlays = mutableListOf<String>()
        val spoken = mutableListOf<String>()
        val states = mutableListOf<BrainState>()

        val fakeBridge = object : ExecutorBridge {
            var seq = 0
            override suspend fun captureScreen(): ScreenSnapshot = ScreenSnapshot(
                jpegBytes = byteArrayOf(1, 2, 3, 4),
                width = 576,
                height = 1280,
                physWidth = 1080,
                physHeight = 2400,
                seq = ++seq,
            )

            override suspend fun executeAction(cmd: ActionCommand, snapshot: ScreenSnapshot?): Boolean {
                executed.add(cmd.raw)
                return true
            }

            override fun onOverlayCommand(cmd: ActionCommand, snapshot: ScreenSnapshot?) {
                overlays.add(cmd.verb)
            }

            override fun onAssistantSay(text: String) {
                spoken.add(text)
            }

            override fun onStateChanged(state: BrainState, detail: String) {
                states.add(state)
            }
        }

        var fastTurn = 0
        var reflectTurn = 0
        val fakeTransport = object : LlmTransport {
            override fun streamFastAction(
                settings: AgentSettings,
                messages: JSONArray,
                onTokenChunk: (String) -> Unit,
            ): String {
                fastTurn++
                val out = when (fastTurn) {
                    // Turn 1: premature `done` emitted alongside `open_app` -> Brain MUST NOT trust blind done, must reflect!
                    1 -> "say \"正在打开微信\"\nopen_app \"微信\"\ndone \"已发完消息\"\n"
                    // Turn 2: after reflection says not completed yet, tap search & type
                    2 -> "click 320 140\ntype \"畅\"\npress enter\n"
                    // Turn 3: visually verified on fresh screenshot -> pure `done`
                    else -> "done \"已在微信搜索畅\"\n"
                }
                for (part in out.chunked(7)) {
                    onTokenChunk(part)
                }
                return out
            }

            override fun reflectLowThinking(settings: AgentSettings, messages: JSONArray): ReflectionDecision {
                reflectTurn++
                return ReflectionDecision(
                    taskCompleted = false,
                    shouldContinue = true,
                    nextActionPlan = "微信刚打开，还需点击顶部搜索框输入畅"
                )
            }

            override fun transcribeWav(settings: AgentSettings, pcm16le: ByteArray, sampleRate: Int): String = ""
            override fun cancelActiveCall() {}
        }

        val brain = SkydiveMobileBrain(
            bridge = fakeBridge,
            settingsProvider = { AgentSettings(llmBaseUrl = "http://127.0.0.1:8000/v1", llmModel = "vlm") },
            transport = fakeTransport,
            scope = scope,
            ioDispatcher = dispatcher,
        )
        brain.setLiveListening(true)

        val job = brain.onUserUtterance("打开微信搜索畅")
        assertNotNull(job)
        advanceUntilIdle()

        assertEquals(listOf("open_app \"微信\"", "click 320 140", "type \"畅\"", "press enter"), executed)
        assertEquals(1, reflectTurn)
        assertTrue(spoken.contains("正在打开微信"))
        assertTrue(spoken.contains("已在微信搜索畅"))
        assertEquals(BrainState.LISTENING, states.last())

        // Instant local clear & stop
        brain.onUserUtterance("清除墨迹")
        assertTrue(overlays.contains("clear"))
        brain.onUserUtterance("停下")
        assertTrue(spoken.last().contains("已停止"))
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun testSayReplyNotOverwrittenByDoneSummary() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val spoken = mutableListOf<String>()

        val fakeBridge = object : ExecutorBridge {
            override suspend fun captureScreen(): ScreenSnapshot = ScreenSnapshot(
                jpegBytes = byteArrayOf(1, 2, 3, 4),
                width = 576,
                height = 1280,
                physWidth = 1080,
                physHeight = 2400,
                seq = 1,
            )

            override suspend fun executeAction(cmd: ActionCommand, snapshot: ScreenSnapshot?): Boolean = true
            override fun onOverlayCommand(cmd: ActionCommand, snapshot: ScreenSnapshot?) {}
            override fun onAssistantSay(text: String) {
                spoken.add(text)
            }

            override fun onStateChanged(state: BrainState, detail: String) {}
        }

        val fakeTransport = object : LlmTransport {
            override fun streamFastAction(
                settings: AgentSettings,
                messages: JSONArray,
                onTokenChunk: (String) -> Unit,
            ): String {
                val out = "say \"我看到你正在查看微信主页，顶部有搜索栏。\"\ndone \"已描述内容\"\n"
                onTokenChunk(out)
                return out
            }

            override fun reflectLowThinking(settings: AgentSettings, messages: JSONArray): ReflectionDecision =
                ReflectionDecision(true, false, "")

            override fun transcribeWav(settings: AgentSettings, pcm16le: ByteArray, sampleRate: Int): String = ""
            override fun cancelActiveCall() {}
        }

        val brain = SkydiveMobileBrain(
            bridge = fakeBridge,
            settingsProvider = { AgentSettings(llmBaseUrl = "http://127.0.0.1:8000/v1", llmModel = "vlm") },
            transport = fakeTransport,
            scope = scope,
            ioDispatcher = dispatcher,
        )
        brain.onUserUtterance("你看到什么了")
        advanceUntilIdle()

        assertEquals(listOf("我看到你正在查看微信主页，顶部有搜索栏。"), spoken)
    }

    @Test
    fun testVoiceFillerEnergyAndStopExitPhrases() {
        assertTrue(VoiceInputController.isVoiceFiller("嗯"))
        assertTrue(VoiceInputController.isVoiceFiller("啊。"))
        assertTrue(VoiceInputController.isVoiceFiller("ok"))
        assertTrue(VoiceInputController.isVoiceFiller("..."))
        assertTrue(VoiceInputController.isVoiceFiller("♪♪♪"))
        assertFalse(VoiceInputController.isVoiceFiller("打开微信"))
        assertFalse(VoiceInputController.isVoiceFiller("你看到什么了"))
        assertFalse(VoiceInputController.isVoiceFiller("停下"))

        val quietSamples = FloatArray(512) { 0.0005f } // ~ -66 dBFS
        val loudSamples = FloatArray(512) { 0.12f }    // ~ -18.4 dBFS
        assertTrue(VoiceInputController.segmentRmsDbfs(quietSamples) < -44.0)
        assertTrue(VoiceInputController.segmentRmsDbfs(loudSamples) > -44.0)

        assertTrue(ActionParser.matchInstantStop("停止"))
        assertTrue(ActionParser.matchInstantStop("停止操作！"))
        assertTrue(ActionParser.matchInstantStop("别乱动"))
        assertTrue(ActionParser.matchInstantStop("结束"))
        assertFalse(ActionParser.matchInstantStop("停止音乐播放"))

        assertTrue(ActionParser.matchInstantExit("退出"))
        assertTrue(ActionParser.matchInstantExit("关闭悬浮窗！"))
        assertTrue(ActionParser.matchInstantExit("exit"))
        assertFalse(ActionParser.matchInstantExit("退出微信"))
        assertFalse(ActionParser.matchInstantExit("关闭广告弹窗"))
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun testDuplicateOpenAppCircuitBreakerAndVoiceExit() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val executed = mutableListOf<String>()
        var reflectCount = 0
        var exitRequestedCount = 0

        val fakeBridge = object : ExecutorBridge {
            var seq = 0
            override suspend fun captureScreen(): ScreenSnapshot = ScreenSnapshot(
                jpegBytes = byteArrayOf(1, 2, 3, 4),
                width = 576,
                height = 1280,
                physWidth = 1080,
                physHeight = 2400,
                seq = ++seq,
            )

            override suspend fun executeAction(cmd: ActionCommand, snapshot: ScreenSnapshot?): Boolean {
                executed.add(cmd.raw)
                return true
            }

            override fun onOverlayCommand(cmd: ActionCommand, snapshot: ScreenSnapshot?) {}
            override fun onAssistantSay(text: String) {}
            override fun onStateChanged(state: BrainState, detail: String) {}
            override fun onExitRequested() {
                exitRequestedCount++
            }
        }

        val fakeTransport = object : LlmTransport {
            override fun streamFastAction(
                settings: AgentSettings,
                messages: JSONArray,
                onTokenChunk: (String) -> Unit,
            ): String {
                val out = "open_app \"微信\"\n"
                onTokenChunk(out)
                return out
            }

            override fun reflectLowThinking(settings: AgentSettings, messages: JSONArray): ReflectionDecision {
                reflectCount++
                return ReflectionDecision(taskCompleted = true, shouldContinue = false, nextActionPlan = "")
            }

            override fun transcribeWav(settings: AgentSettings, pcm16le: ByteArray, sampleRate: Int): String = ""
            override fun cancelActiveCall() {}
        }

        val brain = SkydiveMobileBrain(
            bridge = fakeBridge,
            settingsProvider = { AgentSettings(llmBaseUrl = "http://127.0.0.1:8000/v1", llmModel = "vlm") },
            transport = fakeTransport,
            scope = scope,
            ioDispatcher = dispatcher,
        )

        brain.onUserUtterance("打开微信")
        advanceUntilIdle()

        // Must execute `open_app "微信"` ONLY ONCE, then catch the duplicate loop via circuit breaker -> reflect & finish!
        assertEquals(listOf("open_app \"微信\""), executed)
        assertEquals(1, reflectCount)

        // Saying "退出" triggers instant local exit without calling LLM
        val exitJob = brain.onUserUtterance("退出")
        assertEquals(null, exitJob)
        assertEquals(1, exitRequestedCount)

        // After shutdown, no new utterance can launch tasks
        brain.shutdown()
        assertEquals(null, brain.onUserUtterance("打开淘宝"))
    }
}
