package ai.miniskydive.app.ui

import ai.miniskydive.app.R
import ai.miniskydive.app.brain.AgentSettings
import ai.miniskydive.app.brain.AppPreferences
import ai.miniskydive.app.service.FloatingCompanionService
import ai.miniskydive.app.service.MiniSkydiveAccessibilityService
import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.CheckBox
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat

class MainActivity : AppCompatActivity() {

    private lateinit var prefs: AppPreferences

    private lateinit var accStatusLabel: TextView
    private lateinit var overlayStatusLabel: TextView
    private lateinit var micStatusLabel: TextView
    private var restrictedTipView: View? = null
    private var headerStopBtn: TextView? = null

    private lateinit var llmUrlField: EditText
    private lateinit var llmModelField: EditText
    private lateinit var llmKeyField: EditText

    private lateinit var asrLocalRadio: RadioButton
    private lateinit var asrRemoteRadio: RadioButton
    private lateinit var remoteAsrBox: LinearLayout
    private lateinit var asrUrlField: EditText
    private lateinit var asrModelField: EditText
    private lateinit var asrKeyField: EditText
    private lateinit var ttsEnabledCheck: CheckBox

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = AppPreferences(this)
        window.statusBarColor = Color.parseColor("#0B0F19")
        setContentView(buildRootLayout())
        populateFromPrefs(prefs.load())
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionBadges()
    }

    private fun buildRootLayout(): View {
        val scroll = ScrollView(this).apply {
            setBackgroundColor(Color.parseColor("#0B0F19"))
            isFillViewport = true
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(22), dp(18), dp(140))
        }

        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(16))
        }
        val logoView = ImageView(this).apply {
            setImageResource(R.drawable.brand_mark)
        }
        headerRow.addView(logoView, LinearLayout.LayoutParams(dp(46), dp(46)).apply {
            rightMargin = dp(12)
        })
        val titleCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titleCol.addView(TextView(this).apply {
            text = "MiniSkydive"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            paint.isFakeBoldText = true
        })
        titleCol.addView(TextView(this).apply {
            text = "You Speak, I Act"
            setTextColor(Color.parseColor("#94A3B8"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        })
        headerRow.addView(titleCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val topStop = TextView(this).apply {
            text = "停止运行"
            visibility = if (FloatingCompanionService.isRunningService) View.VISIBLE else View.GONE
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(dp(12), dp(7), dp(12), dp(7))
            background = cardDrawable("#E11D48", "#FB7185", 12f)
            setOnClickListener { stopCompanionService() }
        }
        headerStopBtn = topStop
        headerRow.addView(topStop)
        root.addView(headerRow)

        // 1. Permissions Card
        val permCard = sectionCard("系统权限")
        accStatusLabel = statusTag()
        permCard.addView(
            permissionRow("无障碍服务", "授权查看当前屏幕并执行触控操作", accStatusLabel, "去开启") {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val tipBtn = actionChip("若开关无法点击：打开应用信息 → 右上角 ⋮ → 允许受限设置") {
                val intent = Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName")
                )
                startActivity(intent)
            }
            restrictedTipView = tipBtn
            permCard.addView(tipBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                bottomMargin = dp(10)
            })
        }

        overlayStatusLabel = statusTag()
        permCard.addView(
            permissionRow("悬浮窗", "在其他应用上方显示语音胶囊与屏幕标注", overlayStatusLabel, "去开启") {
                val intent = Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName")
                )
                startActivity(intent)
            }
        )

        micStatusLabel = statusTag()
        permCard.addView(
            permissionRow("麦克风", "实时语音输入与随时打断", micStatusLabel, "去授权") {
                val perms = mutableListOf(Manifest.permission.RECORD_AUDIO)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    perms.add(Manifest.permission.POST_NOTIFICATIONS)
                }
                ActivityCompat.requestPermissions(this, perms.toTypedArray(), 101)
            }
        )
        root.addView(permCard, cardParams())

        // 2. Vision LLM Config Card
        val llmCard = sectionCard("模型配置")
        llmUrlField = inputBox("https://api.example.com/v1")
        llmModelField = inputBox("输入视觉模型名称")
        llmKeyField = inputBox("sk-...", secret = true)

        llmCard.addView(labeledInputRow("Base URL", llmUrlField))
        llmCard.addView(labeledInputRow("Model", llmModelField))
        llmCard.addView(labeledInputRow("API Key", llmKeyField))
        root.addView(llmCard, cardParams())

        // 3. Speech Recognition Card
        val asrCard = sectionCard("语音识别")
        val radioGroup = RadioGroup(this).apply {
            orientation = RadioGroup.VERTICAL
        }
        asrLocalRadio = RadioButton(this).apply {
            id = View.generateViewId()
            text = "本地语音识别"
            setTextColor(Color.parseColor("#E2E8F0"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
        }
        asrRemoteRadio = RadioButton(this).apply {
            id = View.generateViewId()
            text = "自定义语音接口"
            setTextColor(Color.parseColor("#E2E8F0"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
        }
        radioGroup.addView(asrLocalRadio)
        radioGroup.addView(asrRemoteRadio)
        asrCard.addView(radioGroup)

        remoteAsrBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            setPadding(0, dp(8), 0, 0)
        }
        asrUrlField = inputBox("https://api.example.com/v1/audio/transcriptions")
        asrModelField = inputBox("输入 ASR 模型名称")
        asrKeyField = inputBox("独立 ASR Key (留空则复用 LLM Key)", secret = true)
        remoteAsrBox.addView(labeledInputRow("ASR URL", asrUrlField))
        remoteAsrBox.addView(labeledInputRow("ASR Model", asrModelField))
        remoteAsrBox.addView(labeledInputRow("ASR Key", asrKeyField))
        asrCard.addView(remoteAsrBox)

        radioGroup.setOnCheckedChangeListener { _, checkedId ->
            remoteAsrBox.visibility = if (checkedId == asrRemoteRadio.id) View.VISIBLE else View.GONE
        }
        root.addView(asrCard, cardParams())

        // 3b. Voice Output (TTS) Card
        val ttsCard = sectionCard("语音输出 (TTS)")
        ttsEnabledCheck = CheckBox(this).apply {
            text = "启用助手语音播报（说话或点击停止可立即打断）"
            setTextColor(Color.parseColor("#E2E8F0"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            isChecked = true
        }
        ttsCard.addView(ttsEnabledCheck)
        root.addView(ttsCard, cardParams())

        // 4. Launch / Stop Buttons
        val launchBtn = primaryButton("保存并启动", "#4F46E5", "#06B6D4") {
            saveAndLaunchCompanion()
        }
        val stopBtn = primaryButton("停止运行", "#1E293B", "#475569") {
            stopCompanionService()
        }
        root.addView(launchBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(6)
        })
        root.addView(stopBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(10)
        })

        scroll.addView(root)
        return scroll
    }

    private fun populateFromPrefs(s: AgentSettings) {
        llmUrlField.setText(s.llmBaseUrl)
        llmModelField.setText(s.llmModel)
        llmKeyField.setText(s.llmApiKey)
        asrUrlField.setText(s.asrEndpoint)
        asrModelField.setText(s.asrModel)
        asrKeyField.setText(s.asrApiKey)
        if (s.asrMode == "remote") {
            asrRemoteRadio.isChecked = true
            remoteAsrBox.visibility = View.VISIBLE
        } else {
            asrLocalRadio.isChecked = true
            remoteAsrBox.visibility = View.GONE
        }
        ttsEnabledCheck.isChecked = s.ttsEnabled
    }

    private fun collectSettings(): AgentSettings = AgentSettings(
        llmBaseUrl = AppPreferences.sanitizeAsciiField(llmUrlField.text?.toString().orEmpty()),
        llmModel = AppPreferences.sanitizeAsciiField(llmModelField.text?.toString().orEmpty()),
        llmApiKey = AppPreferences.sanitizeAsciiField(llmKeyField.text?.toString().orEmpty()),
        asrMode = if (asrRemoteRadio.isChecked) "remote" else "local",
        asrEndpoint = AppPreferences.sanitizeAsciiField(asrUrlField.text?.toString().orEmpty()),
        asrModel = AppPreferences.sanitizeAsciiField(asrModelField.text?.toString().orEmpty()),
        asrApiKey = AppPreferences.sanitizeAsciiField(asrKeyField.text?.toString().orEmpty()),
        ttsEnabled = ttsEnabledCheck.isChecked,
    )

    private fun saveAndLaunchCompanion() {
        val settings = collectSettings()
        prefs.save(settings)

        if (!Settings.canDrawOverlays(this)) {
            Toast.makeText(this, "请先开启「悬浮窗权限」", Toast.LENGTH_LONG).show()
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
            return
        }
        if (!isAccessibilityEnabled()) {
            Toast.makeText(this, "已保存配置！请开启「MiniSkydive 无障碍服务」以便控屏", Toast.LENGTH_LONG).show()
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            return
        }

        val svcIntent = Intent(this, FloatingCompanionService::class.java)
        ContextCompat.startForegroundService(this, svcIntent)
        headerStopBtn?.visibility = View.VISIBLE
        Toast.makeText(this, "MiniSkydive 悬浮胶囊已启动！点击胶囊右侧 ✕ 可随时退出", Toast.LENGTH_LONG).show()
    }

    private fun stopCompanionService() {
        val stopIntent = Intent(this, FloatingCompanionService::class.java)
            .setAction(FloatingCompanionService.ACTION_STOP_SERVICE)
        try {
            if (FloatingCompanionService.isRunningService) {
                startService(stopIntent)
            }
        } catch (_: Exception) {
        }
        stopService(Intent(this, FloatingCompanionService::class.java))
        headerStopBtn?.visibility = View.GONE
        Toast.makeText(this, "已停止运行并退出悬浮窗", Toast.LENGTH_SHORT).show()
    }

    private fun refreshPermissionBadges() {
        val accOk = isAccessibilityEnabled()
        setBadgeState(accStatusLabel, accOk)
        restrictedTipView?.visibility = if (accOk) View.GONE else View.VISIBLE
        setBadgeState(overlayStatusLabel, Settings.canDrawOverlays(this))
        val micOk = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        setBadgeState(micStatusLabel, micOk)
        headerStopBtn?.visibility = if (FloatingCompanionService.isRunningService) View.VISIBLE else View.GONE
    }

    private fun isAccessibilityEnabled(): Boolean {
        if (MiniSkydiveAccessibilityService.activeInstance != null) return true
        val expected = ComponentName(this, MiniSkydiveAccessibilityService::class.java).flattenToString()
        val expectedShort = ComponentName(this, MiniSkydiveAccessibilityService::class.java).flattenToShortString()
        val enabled = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
        return enabled.split(':').any { it.equals(expected, ignoreCase = true) || it.equals(expectedShort, ignoreCase = true) }
    }

    private fun setBadgeState(tv: TextView, granted: Boolean) {
        tv.text = if (granted) "已开启" else "未开启"
        tv.setTextColor(Color.parseColor(if (granted) "#10B981" else "#F59E0B"))
        tv.background = cardDrawable(if (granted) "#1A10B981" else "#1AF59E0B", if (granted) "#10B981" else "#F59E0B", 12f)
    }

    private fun sectionCard(header: String): LinearLayout =
        LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(15), dp(14), dp(15), dp(14))
            background = cardDrawable("#131B2E", "#26324D", 16f)
            addView(TextView(context).apply {
                text = header
                setTextColor(Color.parseColor("#38BDF8"))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                paint.isFakeBoldText = true
                setPadding(0, 0, 0, dp(10))
            })
        }

    private fun permissionRow(
        title: String,
        desc: String,
        badge: TextView,
        btnLabel: String,
        onGrant: () -> Unit,
    ): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, dp(10))
        }
        val left = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        left.addView(TextView(this).apply {
            text = title
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            paint.isFakeBoldText = true
        })
        left.addView(TextView(this).apply {
            text = desc
            setTextColor(Color.parseColor("#94A3B8"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
        })
        row.addView(left, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(badge, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            leftMargin = dp(8)
        })
        val btn = TextView(this).apply {
            text = btnLabel
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = cardDrawable("#312E81", "#6366F1", 10f)
            setOnClickListener { onGrant() }
        }
        row.addView(btn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            leftMargin = dp(8)
        })
        return row
    }

    private fun labeledInputRow(label: String, field: EditText): View {
        val wrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(4), 0, dp(8))
        }
        wrap.addView(TextView(this).apply {
            text = label
            setTextColor(Color.parseColor("#CBD5E1"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(0, 0, 0, dp(4))
        })
        wrap.addView(field, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        return wrap
    }

    private fun inputBox(hintText: String, secret: Boolean = false): EditText =
        EditText(this).apply {
            hint = hintText
            setHintTextColor(Color.parseColor("#64748B"))
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setSingleLine(true)
            setPadding(dp(12), dp(9), dp(12), dp(9))
            background = cardDrawable("#0F172A", "#334155", 10f)
            inputType = if (secret) {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            } else {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            }
        }

    private fun statusTag(): TextView =
        TextView(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            setPadding(dp(8), dp(4), dp(8), dp(4))
        }

    private fun actionChip(textStr: String, onClick: () -> Unit): TextView =
        TextView(this).apply {
            text = textStr
            setTextColor(Color.parseColor("#FCD34D"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            setPadding(dp(10), dp(7), dp(10), dp(7))
            background = cardDrawable("#1F2937", "#F59E0B", 10f)
            setOnClickListener { onClick() }
        }

    private fun primaryButton(label: String, c1: String, c2: String, onClick: () -> Unit): TextView =
        TextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            paint.isFakeBoldText = true
            setPadding(dp(16), dp(13), dp(16), dp(13))
            background = GradientDrawable(
                GradientDrawable.Orientation.LEFT_RIGHT,
                intArrayOf(Color.parseColor(c1), Color.parseColor(c2))
            ).apply {
                cornerRadius = dp(14).toFloat()
            }
            setOnClickListener { onClick() }
        }

    private fun cardParams(): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(14)
        }

    private fun cardDrawable(fillHex: String, strokeHex: String, radiusDp: Float): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = radiusDp * resources.displayMetrics.density
            setColor(Color.parseColor(fillHex))
            setStroke((1.1f * resources.displayMetrics.density).toInt().coerceAtLeast(1), Color.parseColor(strokeHex))
        }

    private fun dp(v: Int): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()
}
