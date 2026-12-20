package ai.miniskydive.app.brain

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

data class ActionCommand(
    val verb: String,
    val raw: String,
    val x: Float = 0f,
    val y: Float = 0f,
    val x2: Float = 0f,
    val y2: Float = 0f,
    val dx: Int = 0,
    val dy: Int = 0,
    val rx: Float = 0f,
    val ry: Float = 0f,
    val angle: Float = 0f,
    val text: String = "",
    val button: String = "left",
    val keys: List<String> = emptyList(),
    val points: List<Pair<Float, Float>> = emptyList(),
    val ms: Int = 250,
    val color: String = "coral",
    val width: Float = 4.5f,
    val ttlMs: Long = 8000L,
    val isOverlay: Boolean = false,
)

object ActionParser {
    private val STOP_PHRASES = setOf(
        "停", "停下", "停一下", "停下来", "暂停", "停止", "停止操作", "停止运行",
        "别动", "不要动", "别乱动", "别点了", "别操作了", "别执行了",
        "算了", "取消", "不用了", "不做了", "结束", "结束任务", "退出操作", "退出任务",
        "stop", "cancel", "halt", "abort", "pause", "end"
    )
    private val EXIT_PHRASES = setOf(
        "退出", "退出悬浮窗", "关闭悬浮窗", "关掉悬浮窗", "退出助手", "关闭助手", "关闭",
        "exit", "quit", "closeoverlay", "quitapp"
    )
    private val CLEAR_KEYWORDS = listOf(
        "清除画笔", "擦掉", "清除墨迹", "清屏", "把画擦掉", "clear ink", "clear screen", "erase ink"
    )
    private val CODE_FENCE_RE = Regex("^```.*$")
    private val LEADING_BULLET_RE = Regex("^(?:[-*•]|\\d+[.)])\\s+")

    fun matchInstantStop(utterance: String): Boolean {
        val norm = utterance.trim().lowercase()
            .replace(Regex("[\\s。，！？,.!?…~～、]+"), "")
        return norm in STOP_PHRASES
    }

    fun matchInstantExit(utterance: String): Boolean {
        val norm = utterance.trim().lowercase()
            .replace(Regex("[\\s。，！？,.!?…~～、]+"), "")
        return norm in EXIT_PHRASES
    }

    fun matchInstantClear(utterance: String): ActionCommand? {
        val norm = utterance.trim().lowercase()
        if (norm == "clear" || CLEAR_KEYWORDS.any { norm.contains(it) }) {
            return ActionCommand(verb = "clear", raw = "clear", isOverlay = true)
        }
        return null
    }

    fun tokenize(line: String): List<String> {
        val out = mutableListOf<String>()
        val sb = StringBuilder()
        var quote: Char? = null
        var i = 0
        while (i < line.length) {
            val c = line[i]
            if (quote != null) {
                if (c == '\\' && i + 1 < line.length) {
                    val next = line[i + 1]
                    when (next) {
                        'n' -> sb.append('\n')
                        't' -> sb.append('\t')
                        '"', '\'', '\\' -> sb.append(next)
                        else -> {
                            sb.append('\\')
                            sb.append(next)
                        }
                    }
                    i += 2
                    continue
                } else if (c == quote) {
                    quote = null
                    i++
                    continue
                } else {
                    sb.append(c)
                }
            } else {
                when {
                    c == '"' || c == '\'' -> quote = c
                    c.isWhitespace() -> {
                        if (sb.isNotEmpty()) {
                            out.add(sb.toString())
                            sb.clear()
                        }
                    }
                    else -> sb.append(c)
                }
            }
            i++
        }
        if (sb.isNotEmpty()) {
            out.add(sb.toString())
        }
        return out
    }

    fun parseLine(rawLine: String): ActionCommand? {
        var line = rawLine.trim()
        if (line.isEmpty() || CODE_FENCE_RE.matches(line) || line.startsWith("#") || line.startsWith("//")) {
            return null
        }
        line = LEADING_BULLET_RE.replace(line, "").trim()
        if (line.isEmpty()) return null

        val tokens = tokenize(line)
        if (tokens.isEmpty()) return null
        val verbRaw = tokens[0].lowercase()
        val argsRaw = tokens.drop(1)

        // Separate trailing `key=value` style options for drawing/overlay commands
        val opts = mutableMapOf<String, String>()
        val pos = mutableListOf<String>()
        for (tok in argsRaw) {
            val eq = tok.indexOf('=')
            if (eq > 0 && tok.substring(0, eq).lowercase() in setOf("color", "width", "ttl", "bg", "tool")) {
                opts[tok.substring(0, eq).lowercase()] = tok.substring(eq + 1)
            } else {
                pos.add(tok)
            }
        }
        val color = opts["color"] ?: "coral"
        val strokeW = opts["width"]?.toFloatOrNull()?.coerceIn(1.5f, 32f) ?: 4.5f
        val ttl = (opts["ttl"]?.toLongOrNull() ?: 10_000L).coerceIn(800L, 20_000L)
        val hasOverlayStyle = opts.isNotEmpty()

        return try {
            when (verbRaw) {
                "noop" -> ActionCommand(verb = "noop", raw = line)
                "escalate" -> ActionCommand(verb = "escalate", raw = line, text = pos.joinToString(" "))
                "clear" -> ActionCommand(verb = "clear", raw = line, isOverlay = true)
                "wait", "sleep" -> {
                    val ms = (pos.firstOrNull()?.toFloatOrNull()?.roundToInt() ?: 350).coerceIn(0, 5000)
                    ActionCommand(verb = "wait", raw = line, ms = ms)
                }
                "say", "speak" -> {
                    val text = extractRestPayload(line, tokens[0], pos)
                    if (text.isBlank()) null else ActionCommand(verb = "say", raw = line, text = text)
                }
                "done", "finish" -> {
                    val text = extractRestPayload(line, tokens[0], pos)
                    ActionCommand(verb = "done", raw = line, text = text)
                }
                "caption" -> {
                    val text = pos.joinToString(" ").trim()
                    if (text.isBlank()) null else ActionCommand(
                        verb = "caption", raw = line, text = text, color = color, ttlMs = ttl, isOverlay = true
                    )
                }
                "label" -> {
                    if (pos.size < 3) return null
                    ActionCommand(
                        verb = "label",
                        raw = line,
                        x = pos[0].toFloat(),
                        y = pos[1].toFloat(),
                        text = pos.drop(2).joinToString(" "),
                        color = color,
                        ttlMs = ttl,
                        isOverlay = true,
                    )
                }
                "click", "tap" -> {
                    if (pos.size < 2) return null
                    val btn = pos.getOrNull(2)?.lowercase() ?: "left"
                    ActionCommand(
                        verb = if (btn == "right") "right_click" else "click",
                        raw = line,
                        x = pos[0].toFloat(),
                        y = pos[1].toFloat(),
                        button = btn,
                    )
                }
                "double_click", "double", "double_tap" -> {
                    if (pos.size < 2) return null
                    ActionCommand(verb = "double_click", raw = line, x = pos[0].toFloat(), y = pos[1].toFloat())
                }
                "right_click", "long_press", "longpress" -> {
                    if (pos.size < 2) return null
                    ActionCommand(verb = "right_click", raw = line, x = pos[0].toFloat(), y = pos[1].toFloat(), button = "right")
                }
                "move" -> {
                    if (pos.size < 2) return null
                    ActionCommand(verb = "move", raw = line, x = pos[0].toFloat(), y = pos[1].toFloat())
                }
                "drag", "swipe" -> {
                    if (pos.size < 4) return null
                    ActionCommand(
                        verb = "drag",
                        raw = line,
                        x = pos[0].toFloat(),
                        y = pos[1].toFloat(),
                        x2 = pos[2].toFloat(),
                        y2 = pos[3].toFloat(),
                    )
                }
                "scroll" -> {
                    if (pos.size < 4) return null
                    ActionCommand(
                        verb = "scroll",
                        raw = line,
                        x = pos[0].toFloat(),
                        y = pos[1].toFloat(),
                        dx = pos[2].toFloat().roundToInt(),
                        dy = pos[3].toFloat().roundToInt(),
                    )
                }
                "type", "input" -> {
                    val text = extractRestPayload(line, tokens[0], argsRaw)
                    if (text.isEmpty()) null else ActionCommand(verb = "type", raw = line, text = text)
                }
                "press", "key", "hotkey" -> {
                    if (pos.isEmpty()) return null
                    val keys = pos.flatMap { it.split("+") }.map { it.trim().lowercase() }.filter { it.isNotEmpty() }
                    if (keys.isEmpty()) null else ActionCommand(verb = "press", raw = line, keys = keys)
                }
                "open_app", "launch" -> {
                    val app = extractRestPayload(line, tokens[0], pos)
                    if (app.isBlank()) null else ActionCommand(verb = "open_app", raw = line, text = app)
                }
                "open_url", "browse" -> {
                    val url = extractRestPayload(line, tokens[0], pos)
                    if (url.isBlank()) null else ActionCommand(verb = "open_url", raw = line, text = url)
                }
                "pen", "marker", "stroke", "curve", "line" -> {
                    val nums = pos.mapNotNull { it.toFloatOrNull() }
                    if (nums.size < 4) return null
                    val pts = mutableListOf<Pair<Float, Float>>()
                    var idx = 0
                    while (idx + 1 < nums.size) {
                        pts.add(nums[idx] to nums[idx + 1])
                        idx += 2
                    }
                    val overlayOnly = verbRaw == "pen" || verbRaw == "marker" || hasOverlayStyle
                    ActionCommand(
                        verb = if (overlayOnly) (if (verbRaw == "marker") "marker" else "pen") else "stroke",
                        raw = line,
                        points = pts,
                        color = color,
                        width = strokeW,
                        ttlMs = ttl,
                        isOverlay = overlayOnly,
                    )
                }
                "circle" -> {
                    if (pos.size < 3) return null
                    val cx = pos[0].toFloat()
                    val cy = pos[1].toFloat()
                    val r = pos[2].toFloat().coerceAtLeast(2f)
                    val segs = (pos.getOrNull(3)?.toIntOrNull() ?: 28).coerceIn(12, 64)
                    val pts = (0..segs).map { i ->
                        val th = 2.0 * PI * i / segs
                        (cx + (r * cos(th)).toFloat()) to (cy + (r * sin(th)).toFloat())
                    }
                    ActionCommand(
                        verb = if (hasOverlayStyle) "pen" else "circle",
                        raw = line,
                        x = cx,
                        y = cy,
                        rx = r,
                        ry = r,
                        points = pts,
                        color = color,
                        width = strokeW,
                        ttlMs = ttl,
                        isOverlay = hasOverlayStyle,
                    )
                }
                "ellipse" -> {
                    if (pos.size < 4) return null
                    val cx = pos[0].toFloat()
                    val cy = pos[1].toFloat()
                    val rx = pos[2].toFloat().coerceAtLeast(2f)
                    val ry = pos[3].toFloat().coerceAtLeast(2f)
                    val angDeg = pos.getOrNull(4)?.toFloatOrNull() ?: 0f
                    val rad = angDeg * PI / 180.0
                    val cs = cos(rad)
                    val sn = sin(rad)
                    val segs = 32
                    val pts = (0..segs).map { i ->
                        val th = 2.0 * PI * i / segs
                        val lx = rx * cos(th)
                        val ly = ry * sin(th)
                        val px = cx + (lx * cs - ly * sn).toFloat()
                        val py = cy + (lx * sn + ly * cs).toFloat()
                        px to py
                    }
                    ActionCommand(
                        verb = if (hasOverlayStyle) "pen" else "ellipse",
                        raw = line,
                        x = cx,
                        y = cy,
                        rx = rx,
                        ry = ry,
                        angle = angDeg,
                        points = pts,
                        color = color,
                        width = strokeW,
                        ttlMs = ttl,
                        isOverlay = hasOverlayStyle,
                    )
                }
                else -> null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun extractRestPayload(line: String, verbToken: String, fallbackTokens: List<String>): String {
        val afterVerb = line.removePrefix(verbToken).trim()
        if (afterVerb.length >= 2 && (
                (afterVerb.startsWith("\"") && afterVerb.endsWith("\"")) ||
                    (afterVerb.startsWith("'") && afterVerb.endsWith("'"))
                )
        ) {
            return tokenize(afterVerb).firstOrNull() ?: afterVerb.substring(1, afterVerb.length - 1)
        }
        return fallbackTokens.joinToString(" ").trim()
    }
}

/** Incremental SSE token chunk -> complete ActionCommand emitter. */
class LineActionParser {
    private val buffer = StringBuilder()

    fun feed(chunk: String): List<ActionCommand> {
        buffer.append(chunk)
        val out = mutableListOf<ActionCommand>()
        while (true) {
            val nl = buffer.indexOf("\n")
            if (nl < 0) break
            val line = buffer.substring(0, nl)
            buffer.delete(0, nl + 1)
            ActionParser.parseLine(line)?.let { out.add(it) }
        }
        return out
    }

    fun flush(): List<ActionCommand> {
        if (buffer.isEmpty()) return emptyList()
        val rem = buffer.toString()
        buffer.clear()
        return listOfNotNull(ActionParser.parseLine(rem))
    }
}
