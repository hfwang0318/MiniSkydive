package ai.miniskydive.app.service

import ai.miniskydive.app.R
import ai.miniskydive.app.brain.ActionCommand
import ai.miniskydive.app.brain.AppPreferences
import ai.miniskydive.app.brain.BrainState
import ai.miniskydive.app.brain.ExecutorBridge
import ai.miniskydive.app.brain.OpenAICompatibleClient
import ai.miniskydive.app.brain.ScreenSnapshot
import ai.miniskydive.app.brain.SkydiveMobileBrain
import ai.miniskydive.app.ui.InkOverlayView
import ai.miniskydive.app.ui.MainActivity
import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

class FloatingCompanionService : Service(), ExecutorBridge {

    private lateinit var prefs: AppPreferences
    private lateinit var windowManager: WindowManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val transport = OpenAICompatibleClient()
    private lateinit var brain: SkydiveMobileBrain
    private lateinit var voiceController: VoiceInputController
    private var microphoneForeground = false

    private var inkView: InkOverlayView? = null
    private var rootContainer: LinearLayout? = null
    private var rootParams: WindowManager.LayoutParams? = null
    private var bubbleCard: TextView? = null
    private var statusBadge: TextView? = null
    private var stopButton: TextView? = null
    private var ttsToggleBtn: TextView? = null
    private var inputDrawer: LinearLayout? = null
    private var promptInput: EditText? = null
    private var hideBubbleRunnable: Runnable? = null
    private var ttsEngine: TextToSpeech? = null
    private val ttsReady = AtomicBoolean(false)
    private val ttsSpeaking = AtomicBoolean(false)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        prefs = AppPreferences(this)
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager

        initTtsEngine()
        brain = SkydiveMobileBrain(
            bridge = this,
            settingsProvider = { prefs.load() },
            transport = transport,
        )
        voiceController = VoiceInputController(
            context = this,
            settingsProvider = { prefs.load() },
            transport = transport,
            isTtsSpeaking = { ttsSpeaking.get() || (ttsEngine?.isSpeaking == true) },
            onSpeechStart = {
                mainHandler.post {
                    if (!isRunningService || !brain.isLiveListening()) return@post
                    stopTts()
                    brain.onVoiceSpeechDetected()
                }
            },
            onTranscript = { text, isPartial ->
                mainHandler.post {
                    if (!isRunningService || !brain.isLiveListening()) return@post
                    stopTts()
                    showFloatingBubble("语音: $text", autoHideMs = 4500L)
                    brain.onUserUtterance(text, isPartial = isPartial)
                }
            },
            onStatusError = { err ->
                mainHandler.post {
                    if (!isRunningService) return@post
                    showFloatingBubble(err, autoHideMs = 6000L)
                }
            }
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP_SERVICE -> {
                shutdownAndExit()
                return START_NOT_STICKY
            }
            ACTION_INTERRUPT_TASK -> {
                closeInputDrawer()
                stopTts()
                brain.interrupt("notification_stop")
            }
            else -> {
                if (!isRunningService) {
                    startCompanion()
                } else if (!microphoneForeground && hasMicPermission()) {
                    microphoneForeground = promoteToForeground()
                    if (microphoneForeground) setVoiceLive(true)
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun startCompanion() {
        microphoneForeground = promoteToForeground()
        if (Settings.canDrawOverlays(this)) {
            installOverlayWindows()
        }

        MiniSkydiveAccessibilityService.overlayVisibilityHook = { visible ->
            mainHandler.post {
                val vis = if (visible) View.VISIBLE else View.INVISIBLE
                rootContainer?.visibility = vis
                inkView?.visibility = vis
            }
        }

        isRunningService = true
        if (microphoneForeground) voiceController.prewarmAsync()
        setVoiceLive(microphoneForeground)
    }

    private fun shutdownAndExit() {
        isRunningService = false
        MiniSkydiveAccessibilityService.overlayVisibilityHook = null
        mainHandler.removeCallbacksAndMessages(null)
        shutdownTts()
        voiceController.release()
        brain.shutdown()
        removeOverlayWindows()
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    override fun onDestroy() {
        isRunningService = false
        MiniSkydiveAccessibilityService.overlayVisibilityHook = null
        mainHandler.removeCallbacksAndMessages(null)
        shutdownTts()
        voiceController.release()
        brain.shutdown()
        removeOverlayWindows()
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    private fun hasMicPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun promoteToForeground(): Boolean {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            "MiniSkydive 实时语音助手",
            NotificationManager.IMPORTANCE_LOW
        )
        nm.createNotificationChannel(channel)

        val openIntent = PendingIntent.getActivity(
            this,
            1,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val interruptIntent = PendingIntent.getService(
            this,
            3,
            Intent(this, FloatingCompanionService::class.java).setAction(ACTION_INTERRUPT_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stopIntent = PendingIntent.getService(
            this,
            2,
            Intent(this, FloatingCompanionService::class.java).setAction(ACTION_STOP_SERVICE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        val notif = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle(getString(R.string.app_name))
            .setContentText("悬浮胶囊运行中 · 点击可随时停止或退出")
            .setContentIntent(openIntent)
            .addAction(Notification.Action.Builder(null, "停止操作", interruptIntent).build())
            .addAction(Notification.Action.Builder(null, "退出悬浮窗", stopIntent).build())
            .setOngoing(true)
            .build()

        if (hasMicPermission()) {
            try {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
                return true
            } catch (_: SecurityException) {
                // The app may have left the foreground before Android granted microphone access.
            }
        }
        @Suppress("DEPRECATION") // NONE is allowed for a non-recording service on Android 13 and earlier.
        val overlayType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE
        }
        startForeground(NOTIF_ID, notif, overlayType)
        return false
    }

    private fun setVoiceLive(enable: Boolean) {
        if (enable && !hasMicPermission()) {
            brain.setLiveListening(false)
            showFloatingBubble("请先在 MiniSkydive 主界面授予麦克风权限", autoHideMs = 5000L)
            return
        }
        if (enable && !microphoneForeground) {
            showFloatingBubble("请回到 MiniSkydive 主界面点击「保存并启动」以开启语音", autoHideMs = 5000L)
            return
        }
        brain.setLiveListening(enable)
        if (enable) {
            voiceController.start()
        } else {
            voiceController.stop()
        }
    }

    private fun installOverlayWindows() {
        if (rootContainer != null) return

        val ink = InkOverlayView(this)
        val inkLp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )
        windowManager.addView(ink, inkLp)
        inkView = ink

        val container = object : LinearLayout(this) {
            override fun dispatchKeyEvent(event: KeyEvent?): Boolean {
                if (event?.keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP &&
                    inputDrawer?.visibility == View.VISIBLE
                ) {
                    closeInputDrawer()
                    return true
                }
                return super.dispatchKeyEvent(event)
            }
        }.apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setOnTouchListener { _, ev ->
                if (ev.actionMasked == MotionEvent.ACTION_OUTSIDE && inputDrawer?.visibility == View.VISIBLE) {
                    closeInputDrawer()
                }
                false
            }
        }

        val bubble = TextView(this).apply {
            visibility = View.GONE
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            maxLines = 12
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(14), dp(10), dp(14), dp(10))
            background = roundedBg("#EE111827", "#6366F1", radiusDp = 16f, strokeDp = 1.3f)
            setOnClickListener { visibility = View.GONE }
        }
        val bubbleLp = LinearLayout.LayoutParams(dp(320), LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(8)
        }
        container.addView(bubble, bubbleLp)
        bubbleCard = bubble

        val drawer = buildTextInputDrawer()
        drawer.visibility = View.GONE
        val drawerLp = LinearLayout.LayoutParams(dp(320), LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(8)
        }
        container.addView(drawer, drawerLp)
        inputDrawer = drawer

        val capsule = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(7), dp(10), dp(7))
            background = roundedBg("#F00F172A", "#6366F1", radiusDp = 28f, strokeDp = 1.4f)
        }

        val badge = TextView(this).apply {
            text = "● 聆听中"
            setTextColor(Color.parseColor("#10B981"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = roundedBg("#2610B981", "#10B981", radiusDp = 18f, strokeDp = 1f)
            setOnClickListener {
                stopTts()
                if (brain.isRunning()) {
                    closeInputDrawer()
                    brain.interrupt("capsule_badge_stop")
                    setVoiceLive(false)
                } else if (brain.isLiveListening()) {
                    brain.interrupt("pause_toggle", silent = true)
                    setVoiceLive(false)
                } else {
                    setVoiceLive(true)
                }
            }
        }
        capsule.addView(badge)
        statusBadge = badge

        val stopBtn = TextView(this).apply {
            text = "■ 停止"
            visibility = View.GONE
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            paint.isFakeBoldText = true
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = roundedBg("#E11D48", "#FB7185", radiusDp = 16f, strokeDp = 1f)
            setOnClickListener {
                closeInputDrawer()
                stopTts()
                brain.interrupt("floating_stop_btn")
            }
        }
        val stopLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { leftMargin = dp(6) }
        capsule.addView(stopBtn, stopLp)
        stopButton = stopBtn

        val ttsBtn = pillIconButton(if (prefs.load().ttsEnabled) "🔊" else "🔇") {
            val cur = prefs.load()
            val next = !cur.ttsEnabled
            prefs.save(cur.copy(ttsEnabled = next))
            if (!next) stopTts()
            ttsToggleBtn?.text = if (next) "🔊" else "🔇"
            showFloatingBubble(if (next) "已开启语音输出" else "已静音语音输出", autoHideMs = 2500L)
        }
        ttsToggleBtn = ttsBtn
        val kbdBtn = pillIconButton("⌨") {
            toggleInputDrawer()
        }
        val setBtn = pillIconButton("⚙") {
            closeInputDrawer()
            val i = Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(i)
        }
        val closeBtn = TextView(this).apply {
            text = "✕"
            setTextColor(Color.parseColor("#FDA4AF"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(dp(9), dp(5), dp(9), dp(5))
            background = roundedBg("#2AE11D48", "#FB7185", radiusDp = 15f, strokeDp = 1f)
            setOnClickListener { shutdownAndExit() }
        }
        capsule.addView(ttsBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) })
        capsule.addView(kbdBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(5) })
        capsule.addView(setBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(5) })
        capsule.addView(closeBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(5) })

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            x = 0
            y = dp(46)
        }

        enableCapsuleDrag(capsule, container, lp)
        container.addView(capsule)
        windowManager.addView(container, lp)
        rootContainer = container
        rootParams = lp
    }

    private fun buildTextInputDrawer(): LinearLayout {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(8), dp(10), dp(8))
            background = roundedBg("#F2111827", "#38BDF8", radiusDp = 16f, strokeDp = 1.2f)
        }
        val input = EditText(this).apply {
            hint = "输入指令…"
            setHintTextColor(Color.parseColor("#94A3B8"))
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setSingleLine(true)
            background = null
        }
        promptInput = input
        box.addView(input, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        val sendBtn = pillIconButton("发送") {
            val txt = input.text?.toString()?.trim().orEmpty()
            if (txt.isNotEmpty()) {
                input.setText("")
                closeInputDrawer()
                stopTts()
                brain.onUserUtterance(txt, isPartial = false)
            }
        }
        val closeDrawerBtn = pillIconButton("✕") {
            closeInputDrawer()
        }
        box.addView(sendBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) })
        box.addView(closeDrawerBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(5) })
        return box
    }

    private fun closeInputDrawer() {
        inputDrawer?.visibility = View.GONE
        setOverlayFocusable(false)
    }

    private fun toggleInputDrawer() {
        val drawer = inputDrawer ?: return
        val opening = drawer.visibility != View.VISIBLE
        if (opening) {
            drawer.visibility = View.VISIBLE
            setOverlayFocusable(true)
            promptInput?.requestFocus()
        } else {
            closeInputDrawer()
        }
    }

    private fun setOverlayFocusable(focusable: Boolean) {
        val container = rootContainer ?: return
        val lp = rootParams ?: return
        lp.flags = if (focusable) {
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        } else {
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
        }
        try {
            windowManager.updateViewLayout(container, lp)
        } catch (_: Exception) {
        }
    }

    private fun enableCapsuleDrag(handle: View, container: View, lp: WindowManager.LayoutParams) {
        var startX = 0
        var startY = 0
        var touchX = 0f
        var touchY = 0f
        var dragging = false

        handle.setOnTouchListener { _, ev ->
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    startX = lp.x
                    startY = lp.y
                    touchX = ev.rawX
                    touchY = ev.rawY
                    dragging = false
                    false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (ev.rawX - touchX).toInt()
                    val dy = (touchY - ev.rawY).toInt()
                    if (!dragging && (abs(dx) > dp(6) || abs(dy) > dp(6))) {
                        dragging = true
                    }
                    if (dragging) {
                        lp.x = startX + dx
                        lp.y = (startY + dy).coerceAtLeast(dp(12))
                        try {
                            windowManager.updateViewLayout(container, lp)
                        } catch (_: Exception) {
                        }
                        true
                    } else {
                        false
                    }
                }
                else -> dragging
            }
        }
    }

    private fun pillIconButton(label: String, onClick: () -> Unit): TextView =
        TextView(this).apply {
            text = label
            setTextColor(Color.parseColor("#E2E8F0"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(dp(9), dp(5), dp(9), dp(5))
            background = roundedBg("#1E293B", "#475569", radiusDp = 15f, strokeDp = 1f)
            setOnClickListener { onClick() }
        }

    private fun removeOverlayWindows() {
        rootContainer?.let {
            try {
                windowManager.removeView(it)
            } catch (_: Exception) {
            }
        }
        rootContainer = null
        inkView?.let {
            try {
                windowManager.removeView(it)
            } catch (_: Exception) {
            }
        }
        inkView = null
    }

    private fun showFloatingBubble(message: String, autoHideMs: Long = 8000L) {
        val card = bubbleCard ?: return
        hideBubbleRunnable?.let { mainHandler.removeCallbacks(it) }
        card.text = message
        card.visibility = View.VISIBLE
        val r = Runnable { card.visibility = View.GONE }
        hideBubbleRunnable = r
        mainHandler.postDelayed(r, autoHideMs)
    }

    // MARK: - ExecutorBridge

    override suspend fun captureScreen(): ScreenSnapshot? {
        val svc = MiniSkydiveAccessibilityService.activeInstance ?: return null
        return svc.captureScreenSnapshot()
    }

    override suspend fun executeAction(cmd: ActionCommand, snapshot: ScreenSnapshot?): Boolean {
        val svc = MiniSkydiveAccessibilityService.activeInstance ?: return false
        return svc.performCommand(cmd, snapshot) { px, py ->
            inkView?.showTouchRipple(px, py)
        }
    }

    override fun onOverlayCommand(cmd: ActionCommand, snapshot: ScreenSnapshot?) {
        inkView?.applyOverlayCommand(cmd, snapshot)
    }

    override fun onAssistantSay(text: String) {
        mainHandler.post {
            showFloatingBubble(text, autoHideMs = 10_000L)
            speakAssistantReply(text)
        }
    }

    private fun initTtsEngine() {
        try {
            ttsEngine = TextToSpeech(applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    ttsReady.set(true)
                    ttsEngine?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {
                            ttsSpeaking.set(true)
                        }

                        override fun onDone(utteranceId: String?) {
                            ttsSpeaking.set(false)
                        }

                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {
                            ttsSpeaking.set(false)
                        }

                        override fun onStop(utteranceId: String?, interrupted: Boolean) {
                            ttsSpeaking.set(false)
                        }
                    })
                }
            }
        } catch (_: Throwable) {
            ttsReady.set(false)
        }
    }

    private fun speakAssistantReply(rawText: String) {
        val cfg = prefs.load()
        ttsToggleBtn?.text = if (cfg.ttsEnabled) "🔊" else "🔇"
        if (!cfg.ttsEnabled || !ttsReady.get()) return
        val engine = ttsEngine ?: return
        val cleaned = rawText
            .replace(Regex("```[\\s\\S]*?```"), " ")
            .replace(Regex("[`*_#]+"), "")
            .replace(Regex("\\s+"), " ")
            .trim()
            .take(320)
        if (cleaned.isEmpty()) return
        val hasCjk = cleaned.any { it.code in 0x4E00..0x9FFF }
        try {
            engine.language = if (hasCjk) Locale.SIMPLIFIED_CHINESE else Locale.US
        } catch (_: Exception) {
        }
        try {
            ttsSpeaking.set(true)
            engine.speak(cleaned, TextToSpeech.QUEUE_FLUSH, null, "skydive_${System.nanoTime()}")
        } catch (_: Exception) {
            ttsSpeaking.set(false)
        }
    }

    private fun stopTts() {
        ttsSpeaking.set(false)
        try {
            ttsEngine?.stop()
        } catch (_: Exception) {
        }
    }

    private fun shutdownTts() {
        stopTts()
        ttsReady.set(false)
        try {
            ttsEngine?.shutdown()
        } catch (_: Exception) {
        }
        ttsEngine = null
    }

    override fun onStateChanged(state: BrainState, detail: String) {
        mainHandler.post {
            val badge = statusBadge ?: return@post
            val (title, fg, border) = when (state) {
                BrainState.LISTENING -> Triple("● 聆听中", "#10B981", "#10B981")
                BrainState.WORKING -> Triple("● 执行中", "#38BDF8", "#38BDF8")
                BrainState.PLANNING -> Triple("● 验证中", "#818CF8", "#818CF8")
                BrainState.PAUSED -> Triple("● 已暂停", "#F59E0B", "#F59E0B")
                BrainState.IDLE -> Triple("● 就绪", "#94A3B8", "#64748B")
            }
            badge.text = title
            badge.setTextColor(Color.parseColor(fg))
            badge.background = roundedBg("#240F172A", border, radiusDp = 18f, strokeDp = 1f)
            stopButton?.visibility = if (state == BrainState.WORKING || state == BrainState.PLANNING) {
                View.VISIBLE
            } else {
                View.GONE
            }
        }
    }

    override fun annotateCrosshair(snapshot: ScreenSnapshot, frameX: Float, frameY: Float): ScreenSnapshot =
        MiniSkydiveAccessibilityService.annotateCrosshairOnJpeg(snapshot, frameX, frameY)

    override fun onExitRequested() {
        mainHandler.post { shutdownAndExit() }
    }

    private fun dp(v: Int): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    private fun roundedBg(fillHex: String, strokeHex: String, radiusDp: Float, strokeDp: Float): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = radiusDp * resources.displayMetrics.density
            setColor(Color.parseColor(fillHex))
            setStroke((strokeDp * resources.displayMetrics.density).toInt().coerceAtLeast(1), Color.parseColor(strokeHex))
        }

    companion object {
        private const val CHANNEL_ID = "miniskydive_companion"
        private const val NOTIF_ID = 8790
        const val ACTION_STOP_SERVICE = "ai.miniskydive.app.STOP_COMPANION"
        const val ACTION_INTERRUPT_TASK = "ai.miniskydive.app.INTERRUPT_TASK"

        @Volatile
        var isRunningService: Boolean = false
    }
}
