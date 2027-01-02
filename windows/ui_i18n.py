"""Centralized English / Simplified Chinese localization for the MiniSkydive Windows client."""
from __future__ import annotations

import ctypes
import locale
import sys
from typing import Any

SUPPORTED_UI_LANGUAGES = ("auto", "en", "zh-CN")

STRINGS: dict[str, dict[str, str]] = {
    "en": {
        # Status badges
        "st_listening": "LISTENING",
        "st_live": "LIVE",
        "st_hearing": "HEARING",
        "st_thinking": "THINKING",
        "st_planning": "PLANNING",
        "st_working": "ACTION",
        "st_action": "ACTION",
        "st_search": "SEARCH",
        "st_tool": "TOOL",
        "st_paused": "PAUSED",
        "st_idle": "IDLE",
        "st_connecting": "SYNC",
        "st_reconnecting": "RETRY",
        "st_offline": "OFFLINE",
        # Floating bar
        "bar_placeholder": "Ask MiniSkydive, or just speak…",
        "bar_placeholder_busy": "Ask MiniSkydive…",
        "bar_placeholder_paused": "Voice paused. Type a request…",
        "btn_stop": "Stop",
        "tip_ink": "Screen ink & captions",
        "tip_api": "API URL, Model & Key",
        "tip_activity": "Recent runs & quit",
        "tip_settings": "Settings",
        # Cards & drawers
        "card_reply_kicker": "MiniSkydive",
        "card_voice_kicker": "LIVE VOICE",
        "btn_restart_admin": "Restart as admin",
        "drawer_api_title": "API & Model",
        "lbl_llm_url": "API base URL",
        "lbl_model": "Model ID",
        "lbl_llm_key": "API key",
        "lbl_key_placeholder": "Enter API key",
        "lbl_asr_short": "Speech recognition",
        "asr_local": "On device",
        "asr_remote": "Remote API",
        "btn_all_settings": "All Settings…",
        "btn_save_apply": "Save & Apply",
        "drawer_act_title": "Recent runs",
        "drawer_act_active": "Active task",
        "btn_full_history": "Full History",
        "btn_quit": "Quit",
        "act_empty": "Speak or type a request to start your first task.",
        "shortcut_foot": "Enter   Send       Ctrl + Space   Voice       Esc   Stop       Esc × 2   Pause",
        "lbl_virtual_cursor": "Virtual AI cursor",
        "lbl_bottom_caption": "Reply captions",
        "btn_clear_ink": "Clear ink",
        # Settings window
        "settings_title": "MiniSkydive Settings",
        "tab_api": "API & Model",
        "tab_general": "General",
        "tab_permissions": "Permissions",
        "tab_shortcuts": "Shortcuts",
        "runtime_connected": "Connected",
        "runtime_offline": "Offline",
        "api_title": "API & Model",
        "grp_llm": "Vision model & realtime API",
        "lbl_protocol": "Protocol",
        "ph_key_keep": "Saved. Leave blank to keep.",
        "btn_clear": "Clear",
        "grp_asr": "Speech recognition",
        "lbl_asr_engine": "Engine",
        "desc_asr_local": "Speech is recognized locally. No API key needed.",
        "lbl_asr_key": "ASR key",
        "saved_synced": "Changes applied",
        "saved_local_offline": "Saved locally. Reconnect to sync.",
        "saved_bad_capture": "Use 640–3840 px and 30–95% quality.",
        "uac_failed": "UAC elevation was cancelled or unavailable.",
        "btn_close": "Close",
        "grp_lang_theme": "Language & appearance",
        "lbl_ui_lang": "Interface language",
        "opt_auto": "System",
        "lbl_theme": "Appearance",
        "opt_dark": "Dark",
        "opt_light": "Light",
        "opt_glass": "Clear Glass",
        "grp_target": "Device & connection",
        "lbl_target": "Control target",
        "opt_windows": "Windows",
        "opt_android": "Android (ADB)",
        "btn_web_mirror": "Open Web Mirror",
        "grp_capture": "Screen capture",
        "lbl_cap_edge": "Longest edge",
        "lbl_cap_quality": "JPEG quality",
        "mic_off": "MUTED",
        "mic_wait": "NO INPUT",
        "mic_local": "LOCAL",
        "tab_microphone": "Microphone",
        "mic_refresh": "Refresh",
        "mic_mute_hint": "Mute your microphone without stopping a task or pausing screen capture.",
        "mic_check": "Local microphone test",
        "mic_level": "Input level",
        "mic_start": "Test for 5s",
        "mic_ready": "Speak during the test to check your input.",
        "mic_title": "Microphone input",
        "mic_mute": "Mute input",
        "mic_default": "Windows default",
        "mic_hint": "Local 5s test · live audio resumes afterwards if enabled",
        "mic_missing": "Input unavailable. Check permissions or refresh.",
        "mic_testing": "Local test · no audio sent",
        "mic_signal": "Input detected",
        "mic_silent": "No input detected",
        "mic_scan": "Refreshing devices…",
        "mic_retry": "Waiting for microphone…",
        "mic_save_failed": "Could not save input settings",
        "grp_behavior": "Behavior",
        "sw_cursor": "Show the virtual AI cursor",
        "sw_caption": "Show short replies and voice transcripts as captions",
        "sw_tts": "Speak replies aloud (TTS)",
        "lbl_asr_profile": "Local ASR model",
        "lbl_display": "Active monitor",
        "opt_disp_auto": "Auto",
        "perm_mic": "Microphone",
        "perm_mic_desc": "Manage microphone access for desktop apps in Windows.",
        "perm_screen": "Overlay capture protection",
        "perm_screen_desc": "Keeps ink and the AI cursor out of screen captures.",
        "st_enabled": "Enabled",
        "perm_uipi": "Administrator access",
        "perm_uipi_std": "Restart as administrator to interact with elevated windows.",
        "perm_uipi_elev": "MiniSkydive is running as administrator.",
        "st_elevated": "Elevated",
        "btn_open_privacy": "Open settings",
        "btn_refresh": "Refresh Status",
        "hk_voice": "Pause or resume voice input",
        "hk_send": "Send request",
        "hk_esc": "Stop the task and clear ink",
        "hk_esc2": "Pause voice and screen capture",
        # History window
        "hist_title": "MiniSkydive Task History",
        "hist_count": "Session Runs ({n})",
        "btn_clear_done": "Clear Finished",
        "hist_empty_title": "No Session History Yet",
        "hist_empty_desc": "Speak or type a request to see its progress here.",
        "btn_rerun": "Run Again",
        "badge_active": "ACTIVE",
        "badge_done": "DONE",
        "badge_stopped": "STOPPED",
        "note_interrupted": "Interrupted: the connection to the brain was lost.",
        "card_warning": "Notice",
        "lbl_ws": "WebSocket URL",
        "lbl_asr_endpoint": "ASR endpoint",
        "lbl_asr_model": "ASR model",
        "ph_model": "Enter a model ID",
        "applying": "Applying…",
        "perm_group": "Windows privacy & access",
        "st_unknown": "Unverified",
        "hk_group_bar": "With the floating bar focused",
        "hk_group_global": "During a connected session",
        # Runtime notices
        "msg_not_sent": "Request not sent. Try again after reconnecting.",
        "msg_mic_unavailable": "Microphone unavailable — check Windows Privacy → Microphone settings.",
        "msg_uipi_toast": "Target window is elevated (Windows UIPI blocked). Take over manually or click Restart as Admin in Settings.",
        "age_now": "now",
        "age_min": "{n}m",
        "age_hour": "{n}h",
    },
    "zh-CN": {
        # Status badges
        "st_listening": "监听中",
        "st_live": "在线",
        "st_hearing": "识别中",
        "st_thinking": "思考中",
        "st_planning": "规划中",
        "st_working": "执行中",
        "st_action": "执行中",
        "st_search": "检索中",
        "st_tool": "工具",
        "st_paused": "已暂停",
        "st_idle": "待机",
        "st_connecting": "同步中",
        "st_reconnecting": "重连中",
        "st_offline": "离线",
        # Floating bar
        "bar_placeholder": "向 MiniSkydive 提问，或直接说话…",
        "bar_placeholder_busy": "向 MiniSkydive 提问…",
        "bar_placeholder_paused": "语音已暂停，仍可输入指令…",
        "btn_stop": "停止",
        "tip_ink": "屏幕标注与字幕",
        "tip_api": "API 地址、模型与密钥",
        "tip_activity": "最近任务与退出",
        "tip_settings": "设置",
        # Cards & drawers
        "card_reply_kicker": "MiniSkydive",
        "card_voice_kicker": "实时语音",
        "btn_restart_admin": "以管理员身份重启",
        "drawer_api_title": "API 与模型",
        "lbl_llm_url": "接口地址",
        "lbl_model": "模型名称",
        "lbl_llm_key": "API 密钥",
        "lbl_key_placeholder": "输入密钥",
        "lbl_asr_short": "语音识别",
        "asr_local": "本地识别",
        "asr_remote": "远程接口",
        "btn_all_settings": "全部设置…",
        "btn_save_apply": "保存并应用",
        "drawer_act_title": "最近任务",
        "drawer_act_active": "正在执行",
        "btn_full_history": "完整历史",
        "btn_quit": "退出程序",
        "act_empty": "说出或输入指令后，任务会出现在这里。",
        "shortcut_foot": "Enter   发送       Ctrl + Space   语音       Esc   停止       Esc × 2   暂停",
        "lbl_virtual_cursor": "虚拟 AI 光标",
        "lbl_bottom_caption": "底部字幕",
        "btn_clear_ink": "清除标注",
        # Settings window
        "settings_title": "MiniSkydive 设置",
        "tab_api": "API 与模型",
        "tab_general": "通用",
        "tab_permissions": "权限",
        "tab_shortcuts": "快捷键",
        "runtime_connected": "服务已连接",
        "runtime_offline": "服务离线",
        "api_title": "API 与模型",
        "grp_llm": "视觉模型与实时接口",
        "lbl_protocol": "协议",
        "ph_key_keep": "已保存，留空可保留原密钥",
        "btn_clear": "清除",
        "grp_asr": "语音识别",
        "lbl_asr_engine": "识别引擎",
        "desc_asr_local": "在本机离线识别语音，无需密钥。",
        "lbl_asr_key": "语音密钥",
        "saved_synced": "设置已生效",
        "saved_local_offline": "已保存到本机，重连后同步",
        "saved_bad_capture": "请输入整数，最长边 640–3840，质量 30–95。",
        "uac_failed": "已取消 UAC 提权或当前环境不支持提权重启。",
        "btn_close": "关闭",
        "grp_lang_theme": "语言与外观",
        "lbl_ui_lang": "界面语言",
        "opt_auto": "跟随系统",
        "lbl_theme": "外观",
        "opt_dark": "深色",
        "opt_light": "浅色",
        "opt_glass": "纯液态玻璃",
        "grp_target": "设备与连接",
        "lbl_target": "控制设备",
        "opt_windows": "Windows 桌面",
        "opt_android": "安卓手机 (ADB)",
        "btn_web_mirror": "打开网页镜像",
        "grp_capture": "屏幕捕获",
        "lbl_cap_edge": "最长边",
        "lbl_cap_quality": "JPEG 质量",
        "mic_off": "已静音",
        "mic_wait": "设备离线",
        "mic_local": "本地测试",
        "tab_microphone": "麦克风",
        "mic_refresh": "刷新设备",
        "mic_mute_hint": "只关闭语音输入，不会中断当前任务或暂停屏幕采集。",
        "mic_check": "本地测试",
        "mic_level": "输入电平",
        "mic_start": "开始测试",
        "mic_ready": "开始后说几句话，观察电平变化。",
        "mic_title": "麦克风输入",
        "mic_mute": "独立静音",
        "mic_default": "Windows 默认设备",
        "mic_hint": "测试持续 5 秒，声音仅在本地处理。结束后自动恢复原有监听状态。",
        "mic_missing": "输入不可用，请检查权限或刷新设备",
        "mic_testing": "正在本地测试，不发送声音",
        "mic_signal": "已检测到输入信号",
        "mic_silent": "未检测到输入信号",
        "mic_scan": "正在刷新设备…",
        "mic_retry": "等待设备重新连接…",
        "mic_save_failed": "无法保存麦克风设置",
        "grp_behavior": "交互",
        "sw_cursor": "显示虚拟 AI 光标",
        "sw_caption": "用底部字幕显示简短回复和语音转写",
        "sw_tts": "朗读助手回复（语音输出）",
        "lbl_asr_profile": "本地识别模型",
        "lbl_display": "目标屏幕",
        "opt_disp_auto": "自动跟随",
        "perm_mic": "麦克风",
        "perm_mic_desc": "允许桌面应用使用麦克风。",
        "perm_screen": "标注层截图保护",
        "perm_screen_desc": "在截图中隐藏屏幕标注和虚拟光标。",
        "st_enabled": "已开启",
        "perm_uipi": "管理员权限",
        "perm_uipi_std": "操作高权限窗口需要以管理员身份重启。",
        "perm_uipi_elev": "MiniSkydive 正以管理员身份运行。",
        "st_elevated": "已提权",
        "btn_open_privacy": "打开系统设置",
        "btn_refresh": "刷新状态",
        "hk_voice": "暂停或恢复语音监听",
        "hk_send": "发送指令",
        "hk_esc": "停止当前任务并清除标注",
        "hk_esc2": "暂停语音和屏幕采集",
        # History window
        "hist_title": "MiniSkydive 任务历史",
        "hist_count": "会话任务（{n}）",
        "btn_clear_done": "清除已完成",
        "hist_empty_title": "暂无任务历史",
        "hist_empty_desc": "说出或输入指令后，可在这里查看执行进度。",
        "btn_rerun": "重新运行",
        "badge_active": "进行中",
        "badge_done": "已完成",
        "badge_stopped": "已停止",
        "note_interrupted": "已中断：与后端的连接断开。",
        "card_warning": "提示",
        "lbl_ws": "实时接口地址",
        "lbl_asr_endpoint": "语音接口地址",
        "lbl_asr_model": "语音模型",
        "ph_model": "输入模型 ID",
        "applying": "正在应用…",
        "perm_group": "Windows 隐私与访问",
        "st_unknown": "未确认",
        "hk_group_bar": "悬浮栏获得焦点时",
        "hk_group_global": "会话连接期间",
        # Runtime notices
        "msg_not_sent": "连接已断开，指令未发送。请在重连后再试。",
        "msg_mic_unavailable": "麦克风不可用——请检查 Windows 隐私设置中的麦克风权限。",
        "msg_uipi_toast": "目标窗口需要管理员权限。请手动操作，或在设置的权限页选择「以管理员身份重启」。",
        "age_now": "刚刚",
        "age_min": "{n}m",
        "age_hour": "{n}h",
    },
}


def detect_system_language() -> str:
    """Return 'zh-CN' if OS UI locale looks Chinese, otherwise 'en'."""
    if sys.platform == "win32":
        try:
            lang_id = ctypes.windll.kernel32.GetUserDefaultUILanguage()  # type: ignore[attr-defined]
            if (int(lang_id) & 0x3FF) == 0x04:  # LANG_CHINESE
                return "zh-CN"
            return "en"
        except Exception:
            pass
    try:
        loc = locale.getdefaultlocale()[0] or ""  # noqa: UP028
        if loc.lower().startswith("zh"):
            return "zh-CN"
    except Exception:
        pass
    return "en"


def resolve_language(pref: str | None) -> str:
    norm = str(pref or "").strip()
    if norm in ("zh", "zh-CN", "zh_CN", "zh-Hans"):
        return "zh-CN"
    if norm == "en":
        return "en"
    if norm == "auto":
        return detect_system_language()
    return "en"


def tr(lang: str, key: str, **fmt: Any) -> str:
    resolved = resolve_language(lang)
    table = STRINGS.get(resolved) or STRINGS["en"]
    template = table.get(key) or STRINGS["en"].get(key) or key
    if fmt:
        try:
            return template.format(**fmt)
        except Exception:
            return template
    return template


def status_label_text(lang: str, raw_status: str) -> str:
    low = str(raw_status or "").strip().lower()
    mapping = {
        "listening": "st_listening",
        "live": "st_live",
        "hearing": "st_hearing",
        "thinking": "st_thinking",
        "planning": "st_planning",
        "plan": "st_planning",
        "working": "st_working",
        "action": "st_action",
        "search": "st_search",
        "recall": "st_search",
        "tool": "st_tool",
        "bash": "st_tool",
        "paused": "st_paused",
        "idle": "st_idle",
        "connecting": "st_connecting",
        "reconnecting": "st_reconnecting",
        "offline": "st_offline",
    }
    key = mapping.get(low)
    if key:
        return tr(lang, key)
    if any(tok in low for tok in ("plan", "think")):
        return tr(lang, "st_thinking")
    if any(tok in low for tok in ("search", "recall")):
        return tr(lang, "st_search")
    if any(tok in low for tok in ("tool", "bash")):
        return tr(lang, "st_tool")
    if "action" in low:
        return tr(lang, "st_action")
    return str(raw_status or "").upper()[:12]
