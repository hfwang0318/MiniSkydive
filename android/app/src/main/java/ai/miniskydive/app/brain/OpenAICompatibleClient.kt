package ai.miniskydive.app.brain

import okhttp3.Call
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStreamReader
import java.net.URI
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

data class ReflectionDecision(
    val taskCompleted: Boolean,
    val shouldContinue: Boolean,
    val nextActionPlan: String,
)

interface LlmTransport {
    fun streamFastAction(
        settings: AgentSettings,
        messages: JSONArray,
        onTokenChunk: (String) -> Unit,
    ): String

    fun reflectLowThinking(
        settings: AgentSettings,
        messages: JSONArray,
    ): ReflectionDecision

    fun transcribeWav(
        settings: AgentSettings,
        pcm16le: ByteArray,
        sampleRate: Int = 16000,
    ): String

    fun cancelActiveCall()
}

class OpenAICompatibleClient(
    private val httpClient: OkHttpClient = defaultHttpClient(),
) : LlmTransport {

    private val activeCallRef = AtomicReference<Call?>(null)

    override fun cancelActiveCall() {
        activeCallRef.getAndSet(null)?.cancel()
    }

    override fun streamFastAction(
        settings: AgentSettings,
        messages: JSONArray,
        onTokenChunk: (String) -> Unit,
    ): String {
        val url = resolveChatCompletionsUrl(AppPreferences.sanitizeAsciiField(settings.llmBaseUrl))
        val cleanModel = AppPreferences.sanitizeAsciiField(settings.llmModel).ifBlank { "gpt-4o" }
        val cleanKey = AppPreferences.sanitizeAsciiField(settings.llmApiKey)
        val payload = JSONObject()
            .put("model", cleanModel)
            .put("messages", messages)
            .put("stream", true)
            .put("temperature", 0.1)
            .put("max_tokens", 512)

        val reqBuilder = Request.Builder()
            .url(url)
            .header("Content-Type", "application/json")
            .header("Accept", "text/event-stream")
            .post(payload.toString().toRequestBody(JSON_MEDIA))

        if (cleanKey.isNotBlank()) {
            reqBuilder.header("Authorization", "Bearer $cleanKey")
        }

        val call = httpClient.newCall(reqBuilder.build())
        activeCallRef.set(call)
        val fullText = StringBuilder()

        try {
            call.execute().use { resp ->
                if (!resp.isSuccessful) {
                    val errMsg = formatHttpError(resp.code, resp.body?.string())
                    throw IOException(errMsg)
                }
                val body = resp.body ?: throw IOException("Empty LLM response body")
                val contentType = resp.header("Content-Type")?.lowercase() ?: ""

                if (!contentType.contains("event-stream")) {
                    val raw = body.string()
                    val trimmed = raw.trim()
                    if (trimmed.startsWith("{")) {
                        val content = extractNonStreamContent(JSONObject(trimmed))
                        if (content.isNotEmpty()) {
                            fullText.append(content)
                            onTokenChunk(content)
                        }
                        return fullText.toString()
                    }
                    // Fallback: some proxies omit text/event-stream header for SSE
                    parseSseLines(trimmed.lineSequence().iterator(), fullText, onTokenChunk)
                    return fullText.toString()
                }

                BufferedReader(InputStreamReader(body.byteStream(), Charsets.UTF_8)).use { reader ->
                    val lineIter = iterator {
                        while (true) {
                            val line = reader.readLine() ?: break
                            yield(line)
                        }
                    }
                    parseSseLines(lineIter, fullText, onTokenChunk)
                }
            }
        } finally {
            activeCallRef.compareAndSet(call, null)
        }
        return fullText.toString()
    }

    override fun reflectLowThinking(
        settings: AgentSettings,
        messages: JSONArray,
    ): ReflectionDecision {
        val url = resolveChatCompletionsUrl(AppPreferences.sanitizeAsciiField(settings.llmBaseUrl))
        val cleanModel = AppPreferences.sanitizeAsciiField(settings.llmModel).ifBlank { "gpt-4o" }
        val cleanKey = AppPreferences.sanitizeAsciiField(settings.llmApiKey)
        val payload = JSONObject()
            .put("model", cleanModel)
            .put("messages", messages)
            .put("stream", false)
            .put("temperature", 0.1)
            .put("max_tokens", 256)

        val reqBuilder = Request.Builder()
            .url(url)
            .header("Content-Type", "application/json")
            .post(payload.toString().toRequestBody(JSON_MEDIA))

        if (cleanKey.isNotBlank()) {
            reqBuilder.header("Authorization", "Bearer $cleanKey")
        }

        val call = httpClient.newCall(reqBuilder.build())
        activeCallRef.set(call)
        try {
            call.execute().use { resp ->
                if (!resp.isSuccessful) {
                    val errMsg = formatHttpError(resp.code, resp.body?.string())
                    throw IOException(errMsg)
                }
                val raw = resp.body?.string() ?: throw IOException("Empty reflection body")
                val content = extractNonStreamContent(JSONObject(raw))
                return parseReflectionJson(content)
            }
        } finally {
            activeCallRef.compareAndSet(call, null)
        }
    }

    override fun transcribeWav(
        settings: AgentSettings,
        pcm16le: ByteArray,
        sampleRate: Int,
    ): String {
        if (pcm16le.isEmpty()) return ""
        val url = resolveAudioTranscriptionsUrl(settings.asrEndpoint)
        val wavBytes = buildWavBytes(pcm16le = pcm16le, sampleRate = sampleRate, channels = 1)

        val multipart = MultipartBody.Builder()
            .setType(MultipartBody.FORM)
            .addFormDataPart(
                "file",
                "utterance.wav",
                wavBytes.toRequestBody("audio/wav".toMediaType())
            )
            .addFormDataPart("model", settings.asrModel.ifBlank { "whisper-1" })
            .build()

        val reqBuilder = Request.Builder()
            .url(url)
            .post(multipart)

        val apiKey = settings.asrApiKey.ifBlank { settings.llmApiKey }
        if (apiKey.isNotBlank()) {
            reqBuilder.header("Authorization", "Bearer ${apiKey.trim()}")
        }

        httpClient.newCall(reqBuilder.build()).execute().use { resp ->
            if (!resp.isSuccessful) {
                val errBody = resp.body?.string()?.take(240) ?: ""
                throw IOException("ASR HTTP ${resp.code}: $errBody")
            }
            val raw = resp.body?.string()?.trim() ?: return ""
            if (!raw.startsWith("{")) return cleanAsrTranscript(raw)
            val obj = JSONObject(raw)
            return if (!obj.isNull("text")) cleanAsrTranscript(obj.optString("text", "")) else ""
        }
    }

    companion object {
        private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()
        private val QWEN_ASR_PREFIX = Regex("^(?:language\\s+[^<\\r\\n]{1,32})?<asr_text>", RegexOption.IGNORE_CASE)
        private val SPECIAL_ASR_TAGS = Regex("<\\|[^|>]{1,24}\\|>")

        fun cleanAsrTranscript(raw: String): String =
            raw.trim()
                .replace(QWEN_ASR_PREFIX, "")
                .replace(Regex("</asr_text>$", RegexOption.IGNORE_CASE), "")
                .replace(SPECIAL_ASR_TAGS, "")
                .trim()

        fun defaultHttpClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(12, TimeUnit.SECONDS)
            .readTimeout(65, TimeUnit.SECONDS)
            .writeTimeout(25, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .build()

        fun resolveChatCompletionsUrl(rawBase: String): String {
            val base = rawBase.trim().trimEnd('/')
            if (base.isEmpty()) return "https://api.openai.com/v1/chat/completions"
            if (base.endsWith("/chat/completions")) return base
            val path = try {
                URI(base).path ?: ""
            } catch (_: Exception) {
                ""
            }
            return if (path.isEmpty() || path == "/") {
                "$base/v1/chat/completions"
            } else {
                "$base/chat/completions"
            }
        }

        fun resolveAudioTranscriptionsUrl(rawEndpoint: String): String {
            val ep = rawEndpoint.trim().trimEnd('/')
            if (ep.isEmpty()) return "https://api.openai.com/v1/audio/transcriptions"
            if (ep.endsWith("/audio/transcriptions")) return ep
            val path = try {
                URI(ep).path ?: ""
            } catch (_: Exception) {
                ""
            }
            return if (path.isEmpty() || path == "/") {
                "$ep/v1/audio/transcriptions"
            } else {
                "$ep/audio/transcriptions"
            }
        }

        private fun parseSseLines(
            lines: Iterator<String>,
            fullText: StringBuilder,
            onTokenChunk: (String) -> Unit,
        ) {
            while (lines.hasNext()) {
                val rawLine = lines.next().trim()
                if (!rawLine.startsWith("data:")) continue
                val data = rawLine.removePrefix("data:").trim()
                if (data.isEmpty()) continue
                if (data == "[DONE]") break

                val json = JSONObject(data)
                if (json.has("error") && !json.isNull("error")) {
                    val err = json.optJSONObject("error")?.optString("message") ?: json.optString("error")
                    throw IOException("LLM stream error: $err")
                }
                val choices = json.optJSONArray("choices") ?: continue
                if (choices.length() == 0) continue
                val first = choices.optJSONObject(0) ?: continue
                val delta = first.optJSONObject("delta")
                val piece = when {
                    delta != null && !delta.isNull("content") -> delta.optString("content", "")
                    !first.isNull("text") -> first.optString("text", "")
                    else -> ""
                }
                if (piece.isNotEmpty()) {
                    fullText.append(piece)
                    onTokenChunk(piece)
                }
            }
        }

        private fun extractNonStreamContent(json: JSONObject): String {
            if (json.has("error") && !json.isNull("error")) {
                val err = json.optJSONObject("error")?.optString("message") ?: json.optString("error")
                throw IOException("LLM error: $err")
            }
            val choices = json.optJSONArray("choices") ?: return ""
            if (choices.length() == 0) return ""
            val first = choices.optJSONObject(0) ?: return ""
            val msg = first.optJSONObject("message")
            if (msg != null && !msg.isNull("content")) {
                return msg.optString("content", "")
            }
            return if (!first.isNull("text")) first.optString("text", "") else ""
        }

        fun parseReflectionJson(raw: String): ReflectionDecision {
            val cleaned = raw.trim()
                .removePrefix("```json")
                .removePrefix("```")
                .removeSuffix("```")
                .trim()
            val start = cleaned.indexOf('{')
            val end = cleaned.lastIndexOf('}')
            if (start < 0 || end <= start) {
                return ReflectionDecision(taskCompleted = false, shouldContinue = false, nextActionPlan = "")
            }
            return try {
                val obj = JSONObject(cleaned.substring(start, end + 1))
                val completed = obj.optBoolean("task_completed", false)
                val cont = obj.optBoolean("should_continue", false) && !completed
                val plan = if (!obj.isNull("next_action_plan")) obj.optString("next_action_plan", "").trim() else ""
                ReflectionDecision(taskCompleted = completed, shouldContinue = cont, nextActionPlan = plan)
            } catch (_: Exception) {
                ReflectionDecision(taskCompleted = false, shouldContinue = false, nextActionPlan = "")
            }
        }

        fun formatHttpError(code: Int, rawBody: String?): String {
            val body = rawBody?.trim().orEmpty()
            if (body.startsWith("{")) {
                try {
                    val obj = JSONObject(body)
                    val msg = obj.optJSONObject("error")?.takeIf { !it.isNull("message") }?.optString("message")
                        ?: if (!obj.isNull("message")) obj.optString("message") else ""
                    if (msg.isNotBlank()) {
                        return msg.trim().take(180)
                    }
                } catch (_: Exception) {
                }
            }
            return if (body.isNotEmpty()) "HTTP $code: ${body.take(160)}" else "HTTP $code"
        }

        fun buildWavBytes(pcm16le: ByteArray, sampleRate: Int = 16000, channels: Int = 1): ByteArray {
            val byteRate = sampleRate * channels * 2
            val blockAlign = (channels * 2).toShort()
            val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            header.put("RIFF".toByteArray(Charsets.US_ASCII))
            header.putInt(36 + pcm16le.size)
            header.put("WAVE".toByteArray(Charsets.US_ASCII))
            header.put("fmt ".toByteArray(Charsets.US_ASCII))
            header.putInt(16) // Subchunk1Size for PCM
            header.putShort(1) // AudioFormat = 1 (PCM)
            header.putShort(channels.toShort())
            header.putInt(sampleRate)
            header.putInt(byteRate)
            header.putShort(blockAlign)
            header.putShort(16) // BitsPerSample
            header.put("data".toByteArray(Charsets.US_ASCII))
            header.putInt(pcm16le.size)

            val out = ByteArrayOutputStream(44 + pcm16le.size)
            out.write(header.array())
            out.write(pcm16le)
            return out.toByteArray()
        }
    }
}
