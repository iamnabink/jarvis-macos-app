import Foundation
import AVFoundation

/// Fish Audio text-to-speech — the JARVIS voice.
///
/// Falls back to `AVSpeechSynthesizer` when no Fish key is set or the call fails,
/// so a fresh install still talks back instead of going silent.
actor FishAudioClient {

    private let endpoint = URL(string: "https://api.fish.audio/v1/tts")!
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    /// Returns MP3 data, or nil when TTS is unavailable and the caller should
    /// fall back to the system voice.
    func synthesize(_ text: String) async -> Data? {
        let (key, voiceID) = await MainActor.run {
            (Config.shared.fishKey, Config.shared.fishVoiceID)
        }
        guard !key.isEmpty else {
            Log.audio.warning("No Fish Audio key set — using the system voice")
            return nil
        }
        guard !text.isEmpty else { return nil }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "reference_id": voiceID,
            "format": "mp3",
        ])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            guard http.statusCode == 200 else {
                Log.audio.error("Fish Audio returned \(http.statusCode, privacy: .public)")
                return nil
            }
            await UsageLog.shared.recordTTS()
            return data
        } catch {
            Log.audio.error("Fish Audio request failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Cheap connectivity probe for the Settings panel.
    func testConnection() async -> ConnectionTest {
        let key = await MainActor.run { Config.shared.fishKey }
        guard !key.isEmpty else { return .failed("No key set") }
        guard let data = await synthesize("Systems nominal."), !data.isEmpty else {
            return .failed("The key was rejected or the service is unreachable")
        }
        return .ok
    }
}

/// System-voice fallback so JARVIS is never mute.
@MainActor
final class SystemVoice {
    static let shared = SystemVoice()
    private let synthesizer = AVSpeechSynthesizer()

    /// Prefers a British voice to stay in character.
    private lazy var voice: AVSpeechSynthesisVoice? = {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        return voices.first { $0.language == "en-GB" && $0.quality == .enhanced }
            ?? voices.first { $0.language == "en-GB" }
            ?? AVSpeechSynthesisVoice(language: "en-GB")
    }()

    func speak(_ text: String) {
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = 0.52
        synthesizer.speak(utterance)
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }
    var isSpeaking: Bool { synthesizer.isSpeaking }
}
