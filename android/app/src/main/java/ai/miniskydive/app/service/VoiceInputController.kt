package ai.miniskydive.app.service

import ai.miniskydive.app.brain.AgentSettings
import ai.miniskydive.app.brain.LlmTransport
import ai.miniskydive.app.brain.LocalSpeechEngine
import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.PowerManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.log10
import kotlin.math.roundToInt
import kotlin.math.sqrt

class VoiceInputController(
    context: Context,
    private val settingsProvider: () -> AgentSettings,
    private val transport: LlmTransport,
    private val isTtsSpeaking: () -> Boolean = { false },
    private val onSpeechStart: () -> Unit,
    private val onTranscript: (text: String, isPartial: Boolean) -> Unit,
    private val onStatusError: (String) -> Unit,
) {
    private val appContext = context.applicationContext
    private val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val localSpeech = LocalSpeechEngine(appContext.assets)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val listeningEnabled = AtomicBoolean(false)
    private var sessionJob: Job? = null
    private var captureJob: Job? = null

    fun isListening(): Boolean = listeningEnabled.get() && captureJob?.isActive == true

    fun prewarmAsync() {
        scope.launch {
            try {
                localSpeech.ensureInitialized()
            } catch (e: Throwable) {
                onStatusError("离线语音模型加载失败: ${e.message ?: "unknown"}")
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun start() {
        if (isListening()) return
        listeningEnabled.set(true)
        sessionJob?.cancel()
        val activeSession = SupervisorJob(scope.coroutineContext[Job])
        sessionJob = activeSession
        val sessionScope = CoroutineScope(activeSession + Dispatchers.IO)
        captureJob = sessionScope.launch {
            try {
                localSpeech.ensureInitialized()
                localSpeech.resetVad()
            } catch (e: Throwable) {
                onStatusError("离线语音引擎初始化异常: ${e.message ?: "unknown"}")
                return@launch
            }

            val sampleRate = 16000
            val minBuf = AudioRecord.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) {
                onStatusError("麦克风初始化失败，请检查录音权限")
                return@launch
            }
            val shortWin = ShortArray(512)
            val floatWin = FloatArray(512)
            var reopenBackoffMs = 350L

            // Outer recovery loop: automatically re-acquires AudioRecord if a video/media app
            // preempts or silences the background microphone stream on Android 10+.
            while (isActive && listeningEnabled.get()) {
                val recorder = try {
                    AudioRecord(
                        MediaRecorder.AudioSource.VOICE_RECOGNITION,
                        sampleRate,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        (minBuf * 2).coerceAtLeast(sampleRate * 2)
                    )
                } catch (e: Exception) {
                    onStatusError("无法打开麦克风: ${e.message}")
                    delay(reopenBackoffMs)
                    reopenBackoffMs = (reopenBackoffMs * 2).coerceAtMost(2500L)
                    continue
                }

                if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                    recorder.release()
                    delay(reopenBackoffMs)
                    reopenBackoffMs = (reopenBackoffMs * 2).coerceAtMost(2500L)
                    continue
                }

                // Attach hardware Acoustic Echo Cancellation (AEC) & Noise Suppression (NS)
                // without switching AudioManager mode so loudspeaker video playback stays normal.
                var aec: AcousticEchoCanceler? = null
                var ns: NoiseSuppressor? = null
                try {
                    if (AcousticEchoCanceler.isAvailable()) {
                        aec = AcousticEchoCanceler.create(recorder.audioSessionId)?.apply { enabled = true }
                    }
                } catch (_: Exception) {
                }
                try {
                    if (NoiseSuppressor.isAvailable()) {
                        ns = NoiseSuppressor.create(recorder.audioSessionId)?.apply { enabled = true }
                    }
                } catch (_: Exception) {
                }

                var voicedWindows = 0
                var bargeInFired = false
                var consecutiveReadErrors = 0
                var consecutiveZeroWindows = 0
                var needReopen = false

                try {
                    recorder.startRecording()
                    reopenBackoffMs = 350L
                    localSpeech.resetVad()

                    while (isActive && listeningEnabled.get()) {
                        var offset = 0
                        var readFailed = false
                        while (offset < 512 && isActive) {
                            val n = recorder.read(shortWin, offset, 512 - offset)
                            if (n <= 0) {
                                readFailed = true
                                break
                            }
                            offset += n
                        }
                        if (readFailed || offset < 512) {
                            consecutiveReadErrors++
                            if (consecutiveReadErrors >= 12) {
                                needReopen = true
                                break
                            }
                            delay(40L)
                            continue
                        }
                        consecutiveReadErrors = 0

                        // Never process ambient audio or trigger screen actions while the phone screen is off/locked
                        if (!powerManager.isInteractive) {
                            if (voicedWindows > 0) {
                                voicedWindows = 0
                                bargeInFired = false
                                localSpeech.resetVad()
                            }
                            continue
                        }

                        var sumSq = 0.0
                        for (i in 0 until 512) {
                            val f = shortWin[i] / 32768.0f
                            floatWin[i] = f
                            sumSq += (f * f).toDouble()
                        }

                        // Detect Android OS privacy silencing (e.g. after video/call app preempts mic):
                        // 120 consecutive all-zero windows (~3.8s) while interactive -> re-open AudioRecord.
                        if (sumSq == 0.0) {
                            consecutiveZeroWindows++
                            if (consecutiveZeroWindows >= 120) {
                                needReopen = true
                                break
                            }
                            continue
                        }
                        consecutiveZeroWindows = 0

                        val winDbfs = rmsDbfsFromMeanSq(sumSq / 512.0)
                        val ttsActive = isTtsSpeaking()
                        val mediaPlaying = audioManager.isMusicActive || ttsActive
                        // During video or assistant TTS playback, require closer/louder user speech to barge-in and avoid self-echo
                        val bargeInThreshold = if (ttsActive) -27.0 else if (mediaPlaying) -30.0 else -44.0
                        val segmentThreshold = if (ttsActive) -34.0 else if (mediaPlaying) -38.0 else -44.0

                        val (speaking, completedSegments) = localSpeech.feedWindow(floatWin)
                        if (speaking && winDbfs >= bargeInThreshold) {
                            voicedWindows++
                            // Require >= ~224ms (7 windows) of near-field speech before interrupting a running task
                            if (voicedWindows >= 7 && !bargeInFired && listeningEnabled.get()) {
                                bargeInFired = true
                                onSpeechStart()
                            }
                        } else if (!speaking) {
                            voicedWindows = 0
                            bargeInFired = false
                        }

                        for (seg in completedSegments) {
                            if (listeningEnabled.get() && segmentRmsDbfs(seg) >= segmentThreshold) {
                                dispatchSegment(sessionScope, seg, sampleRate)
                            }
                        }
                    }
                } catch (_: Exception) {
                    needReopen = true
                } finally {
                    try {
                        aec?.release()
                    } catch (_: Exception) {
                    }
                    try {
                        ns?.release()
                    } catch (_: Exception) {
                    }
                    try {
                        recorder.stop()
                    } catch (_: Exception) {
                    }
                    recorder.release()
                }

                if (needReopen && isActive && listeningEnabled.get()) {
                    delay(reopenBackoffMs)
                    reopenBackoffMs = (reopenBackoffMs * 2).coerceAtMost(2000L)
                }
            }
        }
    }

    private fun dispatchSegment(targetScope: CoroutineScope, samples: FloatArray, sampleRate: Int) {
        targetScope.launch {
            if (!listeningEnabled.get()) return@launch
            val cfg = settingsProvider()
            try {
                val text = if (cfg.asrMode == "remote" && cfg.asrEndpoint.isNotBlank()) {
                    val pcm = floatsToPcm16Le(samples)
                    transport.transcribeWav(cfg, pcm, sampleRate)
                } else {
                    localSpeech.decodeFloatSamples(samples, sampleRate)
                }
                if (!listeningEnabled.get() || !isActive) return@launch
                val cleaned = text.trim()
                if (cleaned.isNotEmpty() && !isVoiceFiller(cleaned)) {
                    onTranscript(cleaned, false)
                }
            } catch (e: Exception) {
                if (listeningEnabled.get() && isActive) {
                    onStatusError("语音识别出错: ${(e.message ?: "unknown").take(90)}")
                }
            }
        }
    }

    fun stop() {
        listeningEnabled.set(false)
        captureJob?.cancel()
        captureJob = null
        sessionJob?.cancel()
        sessionJob = null
    }

    fun release() {
        stop()
        scope.cancel()
        localSpeech.close()
    }

    companion object {
        private val FILLER_WORDS = setOf(
            "嗯", "啊", "呃", "哦", "唉", "喂", "哈", "嗯哼", "好", "好的", "行", "是", "对", "嗯嗯",
            "uh", "um", "hm", "hmm", "ah", "oh", "ok", "okay", "yeah", "yep", "yes", "no", "hi"
        )
        private val PUNCT_STRIP = Regex("[\\s。，！？,.!?…~～、\"'“”‘’()（）\\[\\]【】]+")
        private val CJK_OR_LATIN = Regex("[A-Za-z0-9\\u4e00-\\u9fff]")

        fun isVoiceFiller(text: String): Boolean {
            val cleaned = PUNCT_STRIP.replace(text.trim(), "")
            if (cleaned.isEmpty()) return true
            if (cleaned.lowercase() in FILLER_WORDS) return true
            // Ignore short non-CJK/non-Latin background-music ASR hallucinations
            if (cleaned.length <= 16 && !CJK_OR_LATIN.containsMatchIn(cleaned)) return true
            return false
        }

        fun rmsDbfsFromMeanSq(meanSq: Double): Double {
            if (meanSq <= 1e-12) return -120.0
            return 20.0 * log10(sqrt(meanSq))
        }

        fun segmentRmsDbfs(samples: FloatArray): Double {
            if (samples.isEmpty()) return -120.0
            var sumSq = 0.0
            for (f in samples) {
                sumSq += (f * f).toDouble()
            }
            return rmsDbfsFromMeanSq(sumSq / samples.size.toDouble())
        }

        fun floatsToPcm16Le(samples: FloatArray): ByteArray {
            val buf = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            for (f in samples) {
                val s = (f.coerceIn(-1f, 1f) * 32767f).roundToInt().coerceIn(-32768, 32767).toShort()
                buf.putShort(s)
            }
            return buf.array()
        }
    }
}
