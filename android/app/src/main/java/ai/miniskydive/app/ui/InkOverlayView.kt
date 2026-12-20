package ai.miniskydive.app.ui

import ai.miniskydive.app.brain.ActionCommand
import ai.miniskydive.app.brain.CoordinateMapper
import ai.miniskydive.app.brain.ScreenSnapshot
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.SystemClock
import android.view.View

class InkOverlayView(context: Context) : View(context) {

    private data class StrokeEntry(
        val path: Path,
        val colorInt: Int,
        val strokeWidthPx: Float,
        val isHighlighter: Boolean,
        val createdMs: Long,
        var expiresMs: Long,
    )

    private data class LabelEntry(
        val x: Float,
        val y: Float,
        val text: String,
        val colorInt: Int,
        var expiresMs: Long,
    )

    private data class RippleEntry(
        val x: Float,
        val y: Float,
        val startMs: Long,
        val durationMs: Long = 520L,
    )

    private val strokes = mutableListOf<StrokeEntry>()
    private val labels = mutableListOf<LabelEntry>()
    private val ripples = mutableListOf<RippleEntry>()
    private var captionText: String = ""
    private var captionExpiresMs: Long = 0L

    private val density = resources.displayMetrics.density.coerceAtLeast(1f)
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textSize = 14f * density
        isFakeBoldText = true
        color = Color.WHITE
    }
    private val boxRect = RectF()

    fun showTouchRipple(physX: Float, physY: Float) {
        post {
            ripples.add(RippleEntry(physX, physY, SystemClock.uptimeMillis()))
            postInvalidateOnAnimation()
        }
    }

    fun applyOverlayCommand(cmd: ActionCommand, snap: ScreenSnapshot?) {
        post {
            val now = SystemClock.uptimeMillis()
            val physW = (snap?.physWidth ?: width).coerceAtLeast(1)
            val physH = (snap?.physHeight ?: height).coerceAtLeast(1)
            val frameW = snap?.width ?: physW
            val frameH = snap?.height ?: physH

            when (cmd.verb) {
                "clear" -> {
                    strokes.clear()
                    labels.clear()
                    captionText = ""
                    captionExpiresMs = 0L
                }
                "caption" -> {
                    captionText = cmd.text
                    captionExpiresMs = now + cmd.ttlMs
                }
                "label" -> {
                    val (px, py) = CoordinateMapper.toPhysical(cmd.x, cmd.y, frameW, frameH, physW, physH)
                    labels.add(LabelEntry(px, py, cmd.text, parseNamedColor(cmd.color), now + cmd.ttlMs))
                }
                "pen", "marker" -> {
                    if (cmd.points.size >= 2) {
                        val p = Path()
                        cmd.points.forEachIndexed { i, (fx, fy) ->
                            val (px, py) = CoordinateMapper.toPhysical(fx, fy, frameW, frameH, physW, physH)
                            if (i == 0) p.moveTo(px, py) else p.lineTo(px, py)
                        }
                        val exp = now + cmd.ttlMs
                        // Sync nearby multi-stroke drawings (e.g. flowers/diagrams) so all strokes fade together
                        for (s in strokes) {
                            if (now - s.createdMs < 4000L && s.expiresMs < exp) {
                                s.expiresMs = exp
                            }
                        }
                        strokes.add(
                            StrokeEntry(
                                path = p,
                                colorInt = parseNamedColor(cmd.color),
                                strokeWidthPx = cmd.width * density,
                                isHighlighter = cmd.verb == "marker",
                                createdMs = now,
                                expiresMs = exp,
                            )
                        )
                    }
                }
            }
            postInvalidateOnAnimation()
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val now = SystemClock.uptimeMillis()
        var needsNextFrame = false
        val fadeMs = 1500f

        val sIter = strokes.iterator()
        while (sIter.hasNext()) {
            val s = sIter.next()
            val rem = s.expiresMs + fadeMs.toLong() - now
            if (rem <= 0L) {
                sIter.remove()
                continue
            }
            needsNextFrame = true
            val fadeFactor = if (now <= s.expiresMs) 1f else ((rem.toFloat()) / fadeMs).coerceIn(0f, 1f)
            val baseAlpha = if (s.isHighlighter) 115 else 235
            strokePaint.color = s.colorInt
            strokePaint.alpha = (baseAlpha * fadeFactor).toInt().coerceIn(0, 255)
            strokePaint.strokeWidth = if (s.isHighlighter) s.strokeWidthPx * 2.2f else s.strokeWidthPx
            canvas.drawPath(s.path, strokePaint)
        }

        val lIter = labels.iterator()
        while (lIter.hasNext()) {
            val lb = lIter.next()
            val rem = lb.expiresMs + fadeMs.toLong() - now
            if (rem <= 0L) {
                lIter.remove()
                continue
            }
            needsNextFrame = true
            val fadeFactor = if (now <= lb.expiresMs) 1f else (rem.toFloat() / fadeMs).coerceIn(0f, 1f)
            val padH = 10f * density
            val padV = 6f * density
            val tw = textPaint.measureText(lb.text)
            boxRect.set(lb.x, lb.y - 24f * density, lb.x + tw + padH * 2, lb.y + padV)
            fillPaint.color = lb.colorInt
            fillPaint.alpha = (220 * fadeFactor).toInt()
            canvas.drawRoundRect(boxRect, 8f * density, 8f * density, fillPaint)
            textPaint.alpha = (255 * fadeFactor).toInt()
            canvas.drawText(lb.text, lb.x + padH, lb.y - 5f * density, textPaint)
        }

        if (captionText.isNotBlank()) {
            val rem = captionExpiresMs + 1000L - now
            if (rem <= 0L) {
                captionText = ""
            } else {
                needsNextFrame = true
                val fade = if (now <= captionExpiresMs) 1f else (rem / 1000f).coerceIn(0f, 1f)
                val tw = textPaint.measureText(captionText).coerceAtMost(width * 0.84f)
                val cx = width / 2f
                val by = height * 0.16f
                boxRect.set(cx - tw / 2f - 16f * density, by - 26f * density, cx + tw / 2f + 16f * density, by + 10f * density)
                fillPaint.color = Color.parseColor("#CC0F172A")
                fillPaint.alpha = (225 * fade).toInt()
                canvas.drawRoundRect(boxRect, 14f * density, 14f * density, fillPaint)
                textPaint.alpha = (255 * fade).toInt()
                canvas.drawText(captionText, boxRect.left + 16f * density, by - 3f * density, textPaint)
            }
        }

        val rIter = ripples.iterator()
        while (rIter.hasNext()) {
            val rp = rIter.next()
            val elapsed = now - rp.startMs
            if (elapsed >= rp.durationMs) {
                rIter.remove()
                continue
            }
            needsNextFrame = true
            val p = (elapsed.toFloat() / rp.durationMs).coerceIn(0f, 1f)
            val radius = (10f + 28f * p) * density
            strokePaint.color = Color.parseColor("#FF5A5F")
            strokePaint.alpha = ((1f - p) * 230).toInt()
            strokePaint.strokeWidth = 3f * density
            canvas.drawCircle(rp.x, rp.y, radius, strokePaint)
        }

        if (needsNextFrame) {
            postInvalidateOnAnimation()
        }
    }

    companion object {
        fun parseNamedColor(name: String): Int {
            val n = name.trim().lowercase()
            if (n.startsWith("#")) {
                return try {
                    Color.parseColor(n)
                } catch (_: Exception) {
                    Color.parseColor("#FF6B6B")
                }
            }
            return when (n) {
                "coral", "red", "crimson" -> Color.parseColor("#FF6B6B")
                "amber", "yellow", "gold", "orange" -> Color.parseColor("#F59E0B")
                "sky", "blue", "cyan" -> Color.parseColor("#38BDF8")
                "emerald", "green", "mint" -> Color.parseColor("#10B981")
                "violet", "purple", "pink" -> Color.parseColor("#A855F7")
                "white" -> Color.WHITE
                else -> Color.parseColor("#FF6B6B")
            }
        }
    }
}
