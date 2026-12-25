package ai.miniskydive.app.brain

import android.content.res.AssetManager
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineSenseVoiceModelConfig
import com.k2fsa.sherpa.onnx.SileroVadModelConfig
import com.k2fsa.sherpa.onnx.Vad
import com.k2fsa.sherpa.onnx.VadModelConfig

/**
 * Bundled zero-download offline speech detector & recognizer backed by pre-packaged APK assets:
 * - `models/silero_vad.onnx`
 * - `models/sensevoice/model.int8.onnx` + `models/sensevoice/tokens.txt`
 */
class LocalSpeechEngine(private val assets: AssetManager) {

    @Volatile
    private var vadInstance: Vad? = null

    @Volatile
    private var recognizerInstance: OfflineRecognizer? = null

    private val initLock = Any()
    private val vadLock = Any()
    private val asrLock = Any()

    fun ensureInitialized() {
        if (vadInstance != null && recognizerInstance != null) return
        synchronized(initLock) {
            if (vadInstance == null) {
                val silero = SileroVadModelConfig().apply {
                    model = "models/silero_vad.onnx"
                    threshold = 0.58f
                    minSilenceDuration = 0.40f
                    minSpeechDuration = 0.18f
                    maxSpeechDuration = 8.0f
                    windowSize = 512
                }
                val vadCfg = VadModelConfig().apply {
                    sileroVadModelConfig = silero
                    sampleRate = 16000
                    numThreads = 1
                    provider = "cpu"
                    debug = false
                }
                synchronized(vadLock) {
                    vadInstance = Vad(assets, vadCfg)
                }
            }
            if (recognizerInstance == null) {
                val sv = OfflineSenseVoiceModelConfig().apply {
                    model = "models/sensevoice/model.int8.onnx"
                    language = ""
                    useInverseTextNormalization = true
                }
                val modelCfg = OfflineModelConfig().apply {
                    senseVoice = sv
                    tokens = "models/sensevoice/tokens.txt"
                    numThreads = 3
                    provider = "cpu"
                    debug = false
                }
                val recCfg = OfflineRecognizerConfig().apply {
                    modelConfig = modelCfg
                }
                synchronized(asrLock) {
                    recognizerInstance = OfflineRecognizer(assets, recCfg)
                }
            }
        }
    }

    fun resetVad() {
        synchronized(vadLock) {
            vadInstance?.reset()
            vadInstance?.clear()
        }
    }

    /**
     * Feed a 512-sample 16 kHz mono float window (`-1f..1f`) into local Silero VAD.
     * Returns `(inSpeech, completedSegments)`.
     */
    fun feedWindow(samples512: FloatArray): Pair<Boolean, List<FloatArray>> {
        ensureInitialized()
        synchronized(vadLock) {
            val vad = vadInstance ?: return (false to emptyList())
            vad.acceptWaveform(samples512)
            val speaking = vad.isSpeechDetected()
            if (vad.empty()) return (speaking to emptyList())
            val done = mutableListOf<FloatArray>()
            while (!vad.empty()) {
                val seg = vad.front()
                vad.pop()
                if (seg.samples.size >= 1600) {
                    done.add(seg.samples)
                }
            }
            return (speaking to done)
        }
    }

    fun decodeFloatSamples(samples: FloatArray, sampleRate: Int = 16000): String {
        if (samples.size < 1600) return ""
        ensureInitialized()
        synchronized(asrLock) {
            val rec = recognizerInstance ?: return ""
            val stream = rec.createStream()
            return try {
                stream.acceptWaveform(samples, sampleRate)
                rec.decode(stream)
                rec.getResult(stream).text.trim()
            } finally {
                stream.release()
            }
        }
    }

    fun close() {
        synchronized(vadLock) {
            try {
                vadInstance?.release()
            } catch (_: Exception) {
            }
            vadInstance = null
        }
        synchronized(asrLock) {
            try {
                recognizerInstance?.release()
            } catch (_: Exception) {
            }
            recognizerInstance = null
        }
    }
}
