import AVFoundation
import Foundation
import NaturalLanguage

/// Zero-MB native macOS `AVSpeechSynthesizer` + HTTP `/v1/audio/speech` `AVAudioPlayer`
/// with automatic Chinese/English language detection and instant Barge-in cancellation.
public final class SpeechOutputEngine: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    public var onSpeakingChanged: ((Bool) -> Void)?

    public private(set) var isSpeaking: Bool = false {
        didSet {
            if oldValue != isSpeaking {
                let state = isSpeaking
                let callback = self.onSpeakingChanged
                DispatchQueue.main.async {
                    callback?(state)
                }
            }
        }
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private let lock = NSLock()

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Speak `text` using zero-size macOS native voices (auto-selecting `zh-CN` vs `en-US` by text language).
    public func speakNative(text: String, rate: Double = 1.0, preferredVoice: String = "") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stop()

        let utterance = AVSpeechUtterance(string: trimmed)
        let clampedRate = Float(max(0.5, min(2.0, rate)))
        let baseRate = AVSpeechUtteranceDefaultSpeechRate
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, baseRate * clampedRate))
        utterance.pitchMultiplier = 1.0

        if !preferredVoice.isEmpty,
           preferredVoice != "alloy",
           preferredVoice != "default",
           preferredVoice != "auto",
           let explicit = AVSpeechSynthesisVoice(identifier: preferredVoice) ?? AVSpeechSynthesisVoice(language: preferredVoice) {
            utterance.voice = explicit
        } else {
            let langTag = Self.detectBCP47Language(for: trimmed)
            utterance.voice = Self.bestSystemVoice(forLanguagePrefix: langTag) ?? AVSpeechSynthesisVoice(language: langTag)
        }

        lock.lock()
        isSpeaking = true
        synthesizer.speak(utterance)
        lock.unlock()
    }

    /// Play WAV/MP3 audio bytes synthesized from an OpenAI-compatible `/v1/audio/speech` endpoint.
    public func playAudioData(_ data: Data) {
        guard !data.isEmpty else { return }
        stop()
        lock.lock()
        defer { lock.unlock() }
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            if player.play() {
                self.audioPlayer = player
                self.isSpeaking = true
            }
        } catch {
            NSLog("MiniSkydive TTS audio player error: %@", error.localizedDescription)
        }
    }

    /// Immediately interrupt any active speech synthesis or audio playback (<5ms barge-in).
    public func stop() {
        lock.lock()
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if let player = audioPlayer {
            player.stop()
            audioPlayer = nil
        }
        isSpeaking = false
        lock.unlock()
    }

    static func detectBCP47Language(for text: String) -> String {
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) {
                return "zh-CN"
            }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .simplifiedChinese: return "zh-CN"
            case .traditionalChinese: return "zh-TW"
            case .japanese: return "ja-JP"
            case .korean: return "ko-KR"
            default: return "en-US"
            }
        }
        return "en-US"
    }

    private static func bestSystemVoice(forLanguagePrefix prefix: String) -> AVSpeechSynthesisVoice? {
        let shortPrefix = String(prefix.prefix(2)).lowercased()
        let matching = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(shortPrefix)
        }
        return matching.max { lhs, rhs in
            lhs.quality.rawValue < rhs.quality.rawValue
        }
    }

    // MARK: - Delegates

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        lock.lock()
        if !synthesizer.isSpeaking {
            isSpeaking = false
        }
        lock.unlock()
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        lock.lock()
        if !synthesizer.isSpeaking {
            isSpeaking = false
        }
        lock.unlock()
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        lock.lock()
        if audioPlayer === player {
            audioPlayer = nil
            isSpeaking = false
        }
        lock.unlock()
    }
}
