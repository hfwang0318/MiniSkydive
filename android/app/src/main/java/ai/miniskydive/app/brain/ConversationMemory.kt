package ai.miniskydive.app.brain

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Base64
import java.util.Date
import java.util.Locale

data class ScreenSnapshot(
    val jpegBytes: ByteArray,
    val width: Int,
    val height: Int,
    val physWidth: Int,
    val physHeight: Int,
    val seq: Int,
    val timestampMs: Long = System.currentTimeMillis(),
)

object MobilePrompts {
    const val SYSTEM_PROMPT = """You are MiniSkydive, a real-time voice & vision Android phone agent ("You Speak, I Act").
You observe live Android phone screenshots in exact pixel coordinates `(0, 0)` top-left to `(W, H)` bottom-right.

You operate in two modes sharing this conversation memory:

1. `[MODE: FAST_ACTION]` — Output ONLY valid command lines immediately (NO markdown fences, NO prose explanations):
   - `click X Y` (tap element at pixel X, Y)
   - `double_click X Y` (double-tap)
   - `right_click X Y` (long-press 650ms)
   - `drag X1 Y1 X2 Y2` (touch swipe from X1,Y1 to X2,Y2)
   - `scroll X Y DX DY` (`DY < 0` scrolls DOWN to see lower content; `DY > 0` scrolls UP)
   - `type "text"` (type Chinese, English, or Emoji into the focused input field)
   - `press KEY` (`enter`, `back`, `home`, `recent`)
   - `open_app "App Name"` (direct launch, e.g. `open_app "微信"`, `open_app "小红书"`, `open_app "美团"`, `open_app "淘宝"`, `open_app "Chrome"`, `open_app "设置"`)
   - `open_url "https://..."`
   - `wait MS` (wait 300..2000 ms for UI/page loading)
   - `pen X1 Y1 X2 Y2 ... color=coral width=5 ttl=8000` / `ellipse CX CY RX RY 0 color=coral width=5 ttl=8000` / `circle CX CY R color=amber width=5 ttl=8000` / `clear` (draw on-screen annotation overlay without touching underlying app)
   - `say "short spoken/card reply to user"`
   - `noop` (emit ONLY `noop` if the utterance is background noise, unintended filler, or requires no action)
   - `done "concise internal summary"` (emit ONLY when the user's goal is truly visible/completed on screen)

   Rules for FAST_ACTION:
   - For questions or greetings (e.g. "你好", "你看到什么了", "屏幕上有什么"), emit ONLY `say "..."` — NEVER click, scroll, or open apps.
   - Prefer `open_app "应用名"` over swiping around the home screen to hunt for app icons. Once the requested app is open on screen, emit `say "..."` / `done` and STOP — do not open it again.
   - Emit ONE UI state-changing gesture per turn when navigating unfamiliar screens so you can verify the updated screenshot.
   - Before tapping an input box's Search/Send button, tap the input box first if unfocused, then `type "..."`, then `press enter` or tap the Search button.
   - Never execute destructive actions (payments, transfers, deleting messages/files) without user confirmation.

2. `[MODE: SLOW_REFLECT]` — Verify whether the user's goal actually succeeded on the latest post-action screenshot.
   Return STRICT JSON ONLY:
   `{"task_completed": true/false, "should_continue": true/false, "next_action_plan": "concise next step if continuing, else empty"}`"""
}

class ConversationMemory(
    private val maxTurnsBeforeCompaction: Int = 28,
    private val keepRecentImages: Int = 6,
) {
    data class Turn(
        val role: String,
        val text: String,
        val frame: ScreenSnapshot? = null,
        val tsMs: Long = System.currentTimeMillis(),
    )

    private val turns = mutableListOf<Turn>()
    private val archivedSummaryLines = mutableListOf<String>()
    private val timeFmt = SimpleDateFormat("HH:mm:ss", Locale.US)

    @Synchronized
    fun clear() {
        turns.clear()
        archivedSummaryLines.clear()
    }

    @Synchronized
    fun appendUser(text: String, frame: ScreenSnapshot? = null) {
        turns.add(Turn(role = "user", text = text, frame = frame))
        compactIfNeeded()
    }

    @Synchronized
    fun appendAssistant(text: String) {
        turns.add(Turn(role = "assistant", text = text.ifBlank { "noop" }))
        compactIfNeeded()
    }

    @Synchronized
    fun recordUserCancellation(reason: String) {
        turns.add(
            Turn(
                role = "user",
                text = "[USER STOPPED TASK ($reason)] The user explicitly interrupted the previous task. Do NOT resume or repeat it.",
            )
        )
        turns.add(Turn(role = "assistant", text = "Understood — stopped immediately and will wait for new instructions."))
    }

    private fun compactIfNeeded() {
        if (turns.size <= maxTurnsBeforeCompaction) return
        val targetKeep = (maxTurnsBeforeCompaction / 2).coerceAtLeast(8)
        while (turns.size >= targetKeep + 2) {
            val u = turns.removeAt(0)
            val a = if (turns.isNotEmpty() && turns[0].role == "assistant") turns.removeAt(0) else null
            val ts = timeFmt.format(Date(u.tsMs))
            val uShort = u.text.lineSequence().firstOrNull { !it.startsWith("[MODE:") }?.take(110) ?: u.text.take(110)
            val aShort = a?.text?.replace("\n", "; ")?.take(110) ?: ""
            archivedSummaryLines.add("- [$ts] user: $uShort -> agent: $aShort")
        }
        if (archivedSummaryLines.size > 40) {
            val drop = archivedSummaryLines.size - 40
            repeat(drop) { archivedSummaryLines.removeAt(0) }
        }
    }

    @Synchronized
    fun buildOpenAIMessages(): JSONArray {
        val arr = JSONArray()
        arr.put(JSONObject().put("role", "system").put("content", MobilePrompts.SYSTEM_PROMPT))

        if (archivedSummaryLines.isNotEmpty()) {
            val summary = "[ARCHIVED PHONE MEMORY SUMMARY]\n" + archivedSummaryLines.joinToString("\n")
            arr.put(JSONObject().put("role", "user").put("content", summary))
            arr.put(JSONObject().put("role", "assistant").put("content", "Acknowledged prior phone history."))
        }

        // Only attach raw base64 image payloads for the most recent `keepRecentImages` visual turns
        val imageTurnIndices = turns.mapIndexedNotNull { idx, t -> if (t.frame != null) idx else null }
        val activeImageSet = imageTurnIndices.takeLast(keepRecentImages).toSet()

        for ((idx, t) in turns.withIndex()) {
            if (t.role == "user" && t.frame != null && idx in activeImageSet) {
                val b64 = Base64.getEncoder().encodeToString(t.frame.jpegBytes)
                val content = JSONArray()
                    .put(JSONObject().put("type", "text").put("text", t.text))
                    .put(
                        JSONObject().put("type", "image_url").put(
                            "image_url",
                            JSONObject().put("url", "data:image/jpeg;base64,$b64")
                        )
                    )
                arr.put(JSONObject().put("role", "user").put("content", content))
            } else {
                val note = if (t.frame != null) "${t.text}\n[Historical screenshot seq=${t.frame.seq} (${t.frame.width}x${t.frame.height})]" else t.text
                arr.put(JSONObject().put("role", t.role).put("content", note))
            }
        }
        return arr
    }

    @Synchronized
    fun turnCount(): Int = turns.size

    @Synchronized
    fun archivedCount(): Int = archivedSummaryLines.size
}
