package ai.miniskydive.app.service

import ai.miniskydive.app.brain.ActionCommand
import ai.miniskydive.app.brain.CoordinateMapper
import ai.miniskydive.app.brain.ScreenSnapshot
import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.net.Uri
import android.os.Bundle
import android.util.DisplayMetrics
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume
import kotlin.math.max
import kotlin.math.roundToInt

class MiniSkydiveAccessibilityService : AccessibilityService() {

    private val screenshotExecutor = Executors.newSingleThreadExecutor()
    private val frameSeq = AtomicInteger(0)

    override fun onServiceConnected() {
        super.onServiceConnected()
        activeInstance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Event stream unused; MiniSkydive operates on explicit voice/text tasks
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        if (activeInstance === this) {
            activeInstance = null
        }
        screenshotExecutor.shutdownNow()
        super.onDestroy()
    }

    fun currentPhysicalSize(): Pair<Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return try {
            val bounds = wm.maximumWindowMetrics.bounds
            bounds.width().coerceAtLeast(1) to bounds.height().coerceAtLeast(1)
        } catch (_: Exception) {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            dm.widthPixels.coerceAtLeast(1) to dm.heightPixels.coerceAtLeast(1)
        }
    }

    suspend fun captureScreenSnapshot(maxEdge: Int = 1280, jpegQuality: Int = 62): ScreenSnapshot? {
        overlayVisibilityHook?.invoke(false)
        val rawBitmap = try {
            delay(28L)
            withTimeoutOrNull(2500L) {
                val deferred = CompletableDeferred<Bitmap?>()
                takeScreenshot(
                    Display.DEFAULT_DISPLAY,
                    screenshotExecutor,
                    object : TakeScreenshotCallback {
                        override fun onSuccess(result: ScreenshotResult) {
                            val hwBuf = result.hardwareBuffer
                            val bmp = try {
                                val wrapped = Bitmap.wrapHardwareBuffer(hwBuf, result.colorSpace)
                                wrapped?.copy(Bitmap.Config.ARGB_8888, false).also { wrapped?.recycle() }
                            } catch (_: Exception) {
                                null
                            } finally {
                                hwBuf.close()
                            }
                            deferred.complete(bmp)
                        }

                        override fun onFailure(errorCode: Int) {
                            deferred.complete(null)
                        }
                    }
                )
                deferred.await()
            }
        } finally {
            overlayVisibilityHook?.invoke(true)
        } ?: return null

        return withContext(Dispatchers.Default) {
            val physW = rawBitmap.width
            val physH = rawBitmap.height
            val longest = max(physW, physH)
            val scaled = if (longest > maxEdge) {
                val ratio = maxEdge.toFloat() / longest.toFloat()
                val sw = (physW * ratio).roundToInt().coerceAtLeast(2)
                val sh = (physH * ratio).roundToInt().coerceAtLeast(2)
                Bitmap.createScaledBitmap(rawBitmap, sw, sh, true).also {
                    if (it !== rawBitmap) rawBitmap.recycle()
                }
            } else {
                rawBitmap
            }
            val out = ByteArrayOutputStream(96 * 1024)
            scaled.compress(Bitmap.CompressFormat.JPEG, jpegQuality, out)
            val w = scaled.width
            val h = scaled.height
            scaled.recycle()
            ScreenSnapshot(
                jpegBytes = out.toByteArray(),
                width = w,
                height = h,
                physWidth = physW,
                physHeight = physH,
                seq = frameSeq.incrementAndGet(),
            )
        }
    }

    suspend fun performCommand(
        cmd: ActionCommand,
        snap: ScreenSnapshot?,
        onTouchFeedback: ((Float, Float) -> Unit)? = null,
    ): Boolean {
        val (curW, curH) = currentPhysicalSize()
        val physW = snap?.physWidth ?: curW
        val physH = snap?.physHeight ?: curH
        val frameW = snap?.width ?: physW
        val frameH = snap?.height ?: physH

        return when (cmd.verb) {
            "click", "move" -> {
                val (px, py) = CoordinateMapper.toPhysical(cmd.x, cmd.y, frameW, frameH, physW, physH)
                onTouchFeedback?.invoke(px, py)
                dispatchSinglePath(Path().apply { moveTo(px, py) }, durationMs = 55L)
            }
            "double_click" -> {
                val (px, py) = CoordinateMapper.toPhysical(cmd.x, cmd.y, frameW, frameH, physW, physH)
                onTouchFeedback?.invoke(px, py)
                val p1 = Path().apply { moveTo(px, py) }
                val p2 = Path().apply { moveTo(px, py) }
                val g = GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(p1, 0L, 45L))
                    .addStroke(GestureDescription.StrokeDescription(p2, 105L, 45L))
                    .build()
                awaitGesture(g)
            }
            "right_click" -> {
                val (px, py) = CoordinateMapper.toPhysical(cmd.x, cmd.y, frameW, frameH, physW, physH)
                onTouchFeedback?.invoke(px, py)
                dispatchSinglePath(Path().apply { moveTo(px, py) }, durationMs = 650L)
            }
            "drag" -> {
                val (x1, y1) = CoordinateMapper.toPhysical(cmd.x, cmd.y, frameW, frameH, physW, physH)
                val (x2, y2) = CoordinateMapper.toPhysical(cmd.x2, cmd.y2, frameW, frameH, physW, physH)
                onTouchFeedback?.invoke(x1, y1)
                val path = Path().apply {
                    moveTo(x1, y1)
                    lineTo(x2, y2)
                }
                dispatchSinglePath(path, durationMs = 280L)
            }
            "scroll" -> {
                val (ax, ay) = CoordinateMapper.toPhysical(cmd.x, cmd.y, frameW, frameH, physW, physH)
                val vec = CoordinateMapper.computeNaturalScrollSwipe(ax, ay, cmd.dx, cmd.dy, physW, physH)
                val path = Path().apply {
                    moveTo(vec.startX, vec.startY)
                    lineTo(vec.endX, vec.endY)
                }
                dispatchSinglePath(path, durationMs = vec.durationMs)
            }
            "stroke", "circle", "ellipse" -> {
                if (cmd.points.size < 2) return false
                val path = Path()
                cmd.points.forEachIndexed { idx, (fx, fy) ->
                    val (px, py) = CoordinateMapper.toPhysical(fx, fy, frameW, frameH, physW, physH)
                    if (idx == 0) path.moveTo(px, py) else path.lineTo(px, py)
                }
                dispatchSinglePath(path, durationMs = (cmd.points.size * 18L).coerceIn(180L, 1200L))
            }
            "type" -> injectText(cmd.text)
            "press" -> executeKeyAction(cmd.keys)
            "open_app" -> launchAppByName(cmd.text)
            "open_url" -> openWebUrl(cmd.text)
            else -> false
        }
    }

    private suspend fun dispatchSinglePath(path: Path, durationMs: Long): Boolean {
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0L, durationMs))
            .build()
        return awaitGesture(gesture)
    }

    private suspend fun awaitGesture(gesture: GestureDescription): Boolean =
        withTimeoutOrNull(2500L) {
            suspendCancellableCoroutine { cont ->
                val accepted = dispatchGesture(
                    gesture,
                    object : GestureResultCallback() {
                        override fun onCompleted(gestureDescription: GestureDescription?) {
                            if (cont.isActive) cont.resume(true)
                        }

                        override fun onCancelled(gestureDescription: GestureDescription?) {
                            if (cont.isActive) cont.resume(false)
                        }
                    },
                    null
                )
                if (!accepted && cont.isActive) {
                    cont.resume(false)
                }
            }
        } ?: false

    private fun injectText(text: String): Boolean {
        if (text.isEmpty()) return false
        val root = rootInActiveWindow
        val target = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }
            ?: findFirstEditableNode(root)
            ?: return false

        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        if (target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return true
        }
        // Fallback via system clipboard + paste action
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("miniskydive", text))
        target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        return target.performAction(AccessibilityNodeInfo.ACTION_PASTE)
    }

    private fun findFirstEditableNode(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isEditable && node.isVisibleToUser) return node
        for (i in 0 until node.childCount) {
            val found = findFirstEditableNode(node.getChild(i))
            if (found != null) return found
        }
        return null
    }

    private fun executeKeyAction(keys: List<String>): Boolean {
        val k = keys.lastOrNull()?.lowercase() ?: return false
        return when (k) {
            "back", "esc", "escape" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recent", "recents", "apps" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "enter", "return", "search", "send" -> {
                val root = rootInActiveWindow
                val node = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: findFirstEditableNode(root)
                node?.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id) ?: false
            }
            else -> false
        }
    }

    private fun launchAppByName(rawName: String): Boolean {
        val query = rawName.trim().trim('"', '\'')
        if (query.isEmpty()) return false
        val pm = packageManager

        val candidates = mutableListOf<String>()
        APP_PACKAGES[query.lowercase()]?.let { candidates.addAll(it) }
        if (query.contains('.') && !query.contains(' ')) {
            candidates.add(query)
        }

        for (pkg in candidates) {
            val intent = pm.getLaunchIntentForPackage(pkg)
            if (intent != null) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            }
        }

        // Dynamic search across installed launcher apps (exact label match first, then >=2-char substring)
        val low = query.lowercase()
        val apps = pm.getInstalledApplications(0)
        val matched = apps.firstOrNull { info ->
            pm.getApplicationLabel(info).toString().lowercase() == low
        } ?: if (low.length >= 2) {
            apps.firstOrNull { info ->
                val label = pm.getApplicationLabel(info).toString().lowercase()
                label.contains(low) || (label.length >= 2 && low.contains(label))
            }
        } else {
            null
        }
        if (matched != null) {
            val intent = pm.getLaunchIntentForPackage(matched.packageName)
            if (intent != null) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            }
        }
        return false
    }

    private fun openWebUrl(rawUrl: String): Boolean {
        var url = rawUrl.trim().trim('"', '\'')
        if (url.isEmpty()) return false
        if (!url.contains("://")) {
            url = "https://$url"
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    companion object {
        @Volatile
        var activeInstance: MiniSkydiveAccessibilityService? = null

        @Volatile
        var overlayVisibilityHook: ((Boolean) -> Unit)? = null

        private val APP_PACKAGES: Map<String, List<String>> = mapOf(
            "微信" to listOf("com.tencent.mm"),
            "wechat" to listOf("com.tencent.mm"),
            "qq" to listOf("com.tencent.mobileqq"),
            "小红书" to listOf("com.xingin.xhs"),
            "rednote" to listOf("com.xingin.xhs"),
            "抖音" to listOf("com.ss.android.ugc.aweme"),
            "tiktok" to listOf("com.zhiliaoapp.musically", "com.ss.android.ugc.aweme"),
            "淘宝" to listOf("com.taobao.taobao"),
            "京东" to listOf("com.jingdong.app.mall"),
            "拼多多" to listOf("com.xunmeng.pinduoduo"),
            "美团" to listOf("com.sankuai.meituan"),
            "饿了么" to listOf("me.ele"),
            "支付宝" to listOf("com.eg.android.AlipayGphone"),
            "alipay" to listOf("com.eg.android.AlipayGphone"),
            "高德地图" to listOf("com.autonavi.minimap"),
            "高德" to listOf("com.autonavi.minimap"),
            "百度地图" to listOf("com.baidu.BaiduMap"),
            "bilibili" to listOf("tv.danmaku.bili"),
            "b站" to listOf("tv.danmaku.bili"),
            "哔哩哔哩" to listOf("tv.danmaku.bili"),
            "微博" to listOf("com.sina.weibo"),
            "知乎" to listOf("com.zhihu.android"),
            "网易云音乐" to listOf("com.netease.cloudmusic"),
            "qq音乐" to listOf("com.tencent.qqmusic"),
            "飞书" to listOf("com.ss.android.lark"),
            "lark" to listOf("com.ss.android.lark"),
            "钉钉" to listOf("com.alibaba.android.rimet"),
            "腾讯会议" to listOf("com.tencent.wemeet.app"),
            "携程" to listOf("ctrip.android.view"),
            "滴滴" to listOf("com.sdu.didi.psnger"),
            "浏览器" to listOf("com.android.chrome", "com.huawei.browser", "com.android.browser"),
            "chrome" to listOf("com.android.chrome"),
            "设置" to listOf("com.android.settings"),
            "settings" to listOf("com.android.settings"),
            "相机" to listOf("com.android.camera", "com.huawei.camera"),
            "相册" to listOf("com.google.android.apps.photos", "com.android.gallery3d"),
        )

        fun annotateCrosshairOnJpeg(snapshot: ScreenSnapshot, frameX: Float, frameY: Float): ScreenSnapshot {
            val src = BitmapFactory.decodeByteArray(snapshot.jpegBytes, 0, snapshot.jpegBytes.size) ?: return snapshot
            val mutable = src.copy(Bitmap.Config.ARGB_8888, true) ?: return snapshot
            src.recycle()
            val canvas = Canvas(mutable)
            val cx = frameX.coerceIn(0f, (mutable.width - 1).toFloat())
            val cy = frameY.coerceIn(0f, (mutable.height - 1).toFloat())
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.rgb(255, 56, 64)
                style = Paint.Style.STROKE
                strokeWidth = 3.5f
            }
            canvas.drawCircle(cx, cy, 16f, paint)
            canvas.drawLine(cx - 24f, cy, cx + 24f, cy, paint)
            canvas.drawLine(cx, cy - 24f, cx, cy + 24f, paint)
            val out = ByteArrayOutputStream(snapshot.jpegBytes.size + 4096)
            mutable.compress(Bitmap.CompressFormat.JPEG, 65, out)
            mutable.recycle()
            return snapshot.copy(jpegBytes = out.toByteArray())
        }
    }
}
