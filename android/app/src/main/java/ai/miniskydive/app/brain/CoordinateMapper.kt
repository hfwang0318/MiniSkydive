package ai.miniskydive.app.brain

import kotlin.math.abs
import kotlin.math.roundToInt

data class SwipeVector(val startX: Float, val startY: Float, val endX: Float, val endY: Float, val durationMs: Long)

object CoordinateMapper {
    /**
     * Map Vision-LLM screenshot coordinates `(x, y)` (in `0..frameW, 0..frameH` pixels or `0..1000` normalized)
     * to physical touchscreen coordinates `(0..physW-1, 0..physH-1)`, automatically handling portrait/landscape rotation.
     */
    fun toPhysical(
        x: Float,
        y: Float,
        frameW: Int,
        frameH: Int,
        physW: Int,
        physH: Int,
        coordSpace: String = "pixel",
    ): Pair<Float, Float> {
        var effPhysW = physW.coerceAtLeast(1)
        var effPhysH = physH.coerceAtLeast(1)
        // Auto-align orientation if screenshot aspect and cached physical dimensions flipped
        if (frameW > 0 && frameH > 0) {
            val frameLandscape = frameW > frameH
            val physLandscape = effPhysW > effPhysH
            if (frameLandscape != physLandscape) {
                val tmp = effPhysW
                effPhysW = effPhysH
                effPhysH = tmp
            }
        }

        val nx: Float
        val ny: Float
        if (coordSpace == "pixel" && frameW > 0 && frameH > 0) {
            nx = (x / frameW.toFloat()).coerceIn(0f, 1f)
            ny = (y / frameH.toFloat()).coerceIn(0f, 1f)
        } else if (coordSpace == "pixel") {
            return x.coerceIn(0f, (effPhysW - 1).toFloat()) to y.coerceIn(0f, (effPhysH - 1).toFloat())
        } else {
            nx = (x / 1000f).coerceIn(0f, 1f)
            ny = (y / 1000f).coerceIn(0f, 1f)
        }
        val px = (nx * (effPhysW - 1)).coerceIn(0f, (effPhysW - 1).toFloat())
        val py = (ny * (effPhysH - 1)).coerceIn(0f, (effPhysH - 1).toFloat())
        return px to py
    }

    /**
     * Convert desktop-style `scroll x y dx dy` (`dy < 0` = scroll down content => finger swipes UP)
     * into an edge-safe touchscreen swipe vector inside `12%..88%` width and `15%..85%` height
     * so system edge-back or notification shade pull is never triggered accidentally.
     */
    fun computeNaturalScrollSwipe(
        anchorPhysX: Float,
        anchorPhysY: Float,
        dx: Int,
        dy: Int,
        physW: Int,
        physH: Int,
    ): SwipeVector {
        val w = physW.coerceAtLeast(100).toFloat()
        val h = physH.coerceAtLeast(100).toFloat()
        val sx = anchorPhysX.coerceIn(w * 0.12f, w * 0.88f)
        val sy = anchorPhysY.coerceIn(h * 0.15f, h * 0.85f)

        val stepY = if (dy != 0) (abs(dy).coerceIn(1, 10) / 5f) * (h * 0.34f) else 0f
        val stepX = if (dx != 0) (abs(dx).coerceIn(1, 10) / 5f) * (w * 0.34f) else 0f

        val ex = (sx + if (dx > 0) stepX else -stepX).coerceIn(w * 0.08f, w * 0.92f)
        val ey = (sy + if (dy > 0) stepY else -stepY).coerceIn(h * 0.10f, h * 0.90f)
        return SwipeVector(
            startX = sx.roundToInt().toFloat(),
            startY = sy.roundToInt().toFloat(),
            endX = ex.roundToInt().toFloat(),
            endY = ey.roundToInt().toFloat(),
            durationMs = 280L,
        )
    }
}
