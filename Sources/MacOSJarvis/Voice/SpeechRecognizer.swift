import Foundation
import Speech
import AVFoundation

/// Continuous on-device speech recognition.
///
/// Recognition runs on-device wherever the Mac supports it, so the user's audio
/// never leaves the machine and dictation keeps working offline.
///
/// `SFSpeechRecognizer` holds a task open indefinitely and only marks a result final
/// when that task ends, which is the wrong shape for a back-and-forth conversation.
/// So endpointing is done here: a silence timer fires `Timing.endpointSilence` after
/// the last change to the transcript, that utterance is emitted, and the task is
/// recycled for the next one.
@MainActor
final class SpeechRecognizer: NSObject {

    enum Timing {
        /// Quiet gap that ends an utterance.
        static let endpointSilence: TimeInterval = 1.1
        /// A task left open too long drifts and grows; recycle it when idle.
        static let maxTaskDuration: TimeInterval = 55
    }

    /// Called with each completed utterance, on the main actor.
    var onTranscript: ((String) -> Void)?
    /// Called with a user-presentable failure.
    var onError: ((String) -> Void)?
    /// Called with interim text so the UI can show what is being heard.
    var onPartial: ((String) -> Void)?

    private let recognizer: SFSpeechRecognizer?
    private let engine = AVAudioEngine()

    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var taskStartedAt: Date?

    /// The caller wants the mic on (set by start/stop).
    private var shouldListen = false
    /// Temporarily suspended because JARVIS is thinking or speaking.
    private var paused = false
    /// Text of the utterance currently being accumulated.
    private var pendingTranscript = ""

    override init() {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        super.init()
        recognizer?.delegate = self
    }

    var isAvailable: Bool { recognizer?.isAvailable ?? false }

    // MARK: - Lifecycle

    func start() {
        shouldListen = true
        paused = false
        beginSession()
    }

    func stop() {
        shouldListen = false
        paused = false
        endSession()
    }

    /// Suspend while JARVIS talks, so it does not transcribe its own voice.
    func pause() {
        guard !paused else { return }
        paused = true
        endSession()
    }

    func resume() {
        guard paused || !engineIsRunning else { return }
        paused = false
        if shouldListen { beginSession() }
    }

    private var engineIsRunning: Bool { engine.isRunning }

    // MARK: - Session

    private func beginSession() {
        guard shouldListen, !paused else { return }
        guard task == nil else { return }

        guard let recognizer, recognizer.isAvailable else {
            onError?("Speech recognition is unavailable. Check Siri & Dictation in System Settings.")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Keep audio on the device when this Mac can do it.
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.taskHint = .dictation
        self.request = request
        pendingTranscript = ""
        taskStartedAt = Date()

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                self?.handle(result: result, error: error)
            }
        }

        do {
            try startEngine(feeding: request)
        } catch {
            Log.voice.error("Audio engine failed to start: \(error.localizedDescription, privacy: .public)")
            onError?("Could not open the microphone: \(error.localizedDescription)")
            endSession()
        }
    }

    private func startEngine(feeding request: SFSpeechAudioBufferRecognitionRequest) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)

        // A zero-channel format means the input device is not ready yet.
        guard format.channelCount > 0 else {
            throw NSError(domain: "ai.jarvis.macos", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "No audio input device is available."
            ])
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            request.append(buffer)
        }

        engine.prepare()
        try engine.start()
        Log.voice.info("Microphone open at \(format.sampleRate, privacy: .public) Hz")
    }

    private func endSession() {
        silenceTimer?.invalidate()
        silenceTimer = nil

        if engine.isRunning {
            engine.stop()
        }
        engine.inputNode.removeTap(onBus: 0)

        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        taskStartedAt = nil
        pendingTranscript = ""
    }

    /// Tear the task down and immediately open a fresh one — used after every
    /// utterance so transcripts do not accumulate across turns.
    private func recycleSession() {
        endSession()
        // A beat, so the engine fully releases the input before we reopen it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.beginSession()
        }
    }

    // MARK: - Results

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
            if !text.isEmpty, text != pendingTranscript {
                pendingTranscript = text
                onPartial?(text)
                armSilenceTimer()
            }
            if result.isFinal {
                flush()
                return
            }
            // Recycle a long-lived task once it is between utterances.
            if let started = taskStartedAt,
               Date().timeIntervalSince(started) > Timing.maxTaskDuration,
               pendingTranscript.isEmpty {
                recycleSession()
            }
            return
        }

        guard let error = error as NSError? else { return }

        // 203 (no speech) and 216/301 (task cancelled) are the ordinary quiet paths:
        // a pause in conversation, or our own pause/resume. Not worth surfacing.
        let benign: Set<Int> = [203, 216, 301, 1110]
        if benign.contains(error.code) {
            if shouldListen && !paused { recycleSession() }
            return
        }

        Log.voice.error("Recognition error \(error.code, privacy: .public): \(error.localizedDescription, privacy: .public)")
        if shouldListen && !paused { recycleSession() }
    }

    private func armSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: Timing.endpointSilence, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
    }

    /// Emit whatever has accumulated as one finished utterance.
    private func flush() {
        silenceTimer?.invalidate()
        silenceTimer = nil

        let text = pendingTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingTranscript = ""

        guard !text.isEmpty else {
            if shouldListen && !paused { recycleSession() }
            return
        }

        Log.voice.info("Heard: \(text, privacy: .private)")
        onTranscript?(text)
        // The engine restarts when the caller resumes us after the reply.
        recycleSession()
    }
}

extension SpeechRecognizer: SFSpeechRecognizerDelegate {
    nonisolated func speechRecognizer(_ recognizer: SFSpeechRecognizer, availabilityDidChange available: Bool) {
        Task { @MainActor in
            Log.voice.info("Recognizer availability changed: \(available, privacy: .public)")
            if !available {
                self.onError?("Speech recognition went offline.")
            }
        }
    }
}
