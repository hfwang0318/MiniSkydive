package ai.miniskydive.app.brain

import android.content.Context
import android.content.SharedPreferences

data class AgentSettings(
    val llmBaseUrl: String = "https://api.openai.com/v1",
    val llmModel: String = "gpt-4o",
    val llmApiKey: String = "",
    val asrMode: String = "local", // "local" (bundled offline SenseVoice) | "remote" (OpenAI-compatible ASR)
    val asrEndpoint: String = "https://api.siliconflow.cn/v1/audio/transcriptions",
    val asrModel: String = "FunAudioLLM/SenseVoiceSmall",
    val asrApiKey: String = "",
    val ttsEnabled: Boolean = true,
    val earlyActionOnPartial: Boolean = true,
    val maxSteps: Int = 24,
)

class AppPreferences(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences("miniskydive_prefs", Context.MODE_PRIVATE)

    fun load(): AgentSettings = AgentSettings(
        llmBaseUrl = sanitizeAsciiField(prefs.getString("llm_base_url", "https://api.openai.com/v1") ?: "https://api.openai.com/v1"),
        llmModel = sanitizeAsciiField(prefs.getString("llm_model", "gpt-4o") ?: "gpt-4o"),
        llmApiKey = sanitizeAsciiField(prefs.getString("llm_api_key", "") ?: ""),
        asrMode = prefs.getString("asr_mode", "local") ?: "local",
        asrEndpoint = sanitizeAsciiField(
            prefs.getString("asr_endpoint", "https://api.siliconflow.cn/v1/audio/transcriptions")
                ?: "https://api.siliconflow.cn/v1/audio/transcriptions"
        ),
        asrModel = sanitizeAsciiField(prefs.getString("asr_model", "FunAudioLLM/SenseVoiceSmall") ?: "FunAudioLLM/SenseVoiceSmall"),
        asrApiKey = sanitizeAsciiField(prefs.getString("asr_api_key", "") ?: ""),
        ttsEnabled = prefs.getBoolean("tts_enabled", true),
        earlyActionOnPartial = prefs.getBoolean("early_action_on_partial", true),
        maxSteps = prefs.getInt("max_steps", 24),
    )

    fun save(s: AgentSettings) {
        prefs.edit()
            .putString("llm_base_url", sanitizeAsciiField(s.llmBaseUrl).trimEnd('/'))
            .putString("llm_model", sanitizeAsciiField(s.llmModel))
            .putString("llm_api_key", sanitizeAsciiField(s.llmApiKey))
            .putString("asr_mode", s.asrMode.trim())
            .putString("asr_endpoint", sanitizeAsciiField(s.asrEndpoint))
            .putString("asr_model", sanitizeAsciiField(s.asrModel))
            .putString("asr_api_key", sanitizeAsciiField(s.asrApiKey))
            .putBoolean("tts_enabled", s.ttsEnabled)
            .putBoolean("early_action_on_partial", s.earlyActionOnPartial)
            .putInt("max_steps", s.maxSteps.coerceIn(2, 48))
            .apply()
    }

    companion object {
        private val UNICODE_DASHES = Regex("[\\u2010-\\u2015\\u2212\\uFE58\\uFE63\\uFF0D]")
        private val NON_VISIBLE_ASCII = Regex("[^\\x21-\\x7E]+")

        /** Convert Chinese/mobile IME smart dashes (`–`, `—`, `－`) to ASCII `-` and strip non-ASCII/invisible chars. */
        fun sanitizeAsciiField(raw: String): String =
            raw.replace(UNICODE_DASHES, "-")
                .replace('：', ':')
                .replace('／', '/')
                .replace(NON_VISIBLE_ASCII, "")
    }
}
