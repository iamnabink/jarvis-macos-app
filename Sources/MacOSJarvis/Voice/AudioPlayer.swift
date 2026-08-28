import Foundation
@preconcurrency import AVFoundation

/// Queued playback of the MP3 chunks the speech provider returns, plus the live
/// spectrum the orb renders off the output mixer.
@MainActor
final class AudioPlayer {

    /// Fires when the queue drains — the cue to go back to `idle` and reopen the mic.
    var onFinished: (() -> Void)?
    /// Fires ~43x/sec while audio plays, with `SpectrumAnalyzer.bandCount` values in 0...1.
    var onLevels: (([Float]) -> Void)?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let analyzer = SpectrumAnalyzer()

    /// Canonical format everything is converted into, so the player node keeps
    /// one stable connection regardless of what the TTS endpoint hands back.
    private let canonical = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    /// Buffers scheduled but not yet played back.
    private var inFlight = 0
    /// Bumped on `stop()` so late completion callbacks from a cancelled utterance
    /// cannot fire `onFinished` for the utterance that replaced them.
    private var generation = 0
    private var started = false

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: canonical)
        installLevelTap()
    }

    private func installLevelTap() {
        let mixer = engine.mainMixerNode
        mixer.removeTap(onBus: 0)
        mixer.installTap(onBus: 0, bufferSize: 1024, format: mixer.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            guard let self, let analyzer = self.analyzer,
                  let channel = buffer.floatChannelData?[0] else { return }
            let bands = analyzer.process(channel, count: Int(buffer.frameLength))
            Task { @MainActor in self.onLevels?(bands) }
        }
    }

    private func startEngineIfNeeded() throws {
        guard !started else { return }
        engine.prepare()
        try engine.start()
        started = true
    }

    // MARK: - Queueing

    /// Decode one base64 MP3 chunk and add it to the queue.
    func enqueue(base64: String) async {
        guard let data = Data(base64Encoded: base64), !data.isEmpty else {
            Log.audio.warning("Empty or undecodable audio chunk")
            return
        }
        await enqueue(data: data)
    }

    func enqueue(data: Data) async {
        let currentGeneration = generation
        do {
            let buffer = try await Self.decode(data, to: canonical)
            guard currentGeneration == generation else { return }  // cancelled while decoding

            try startEngineIfNeeded()
            inFlight += 1
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    self?.bufferFinished(generation: currentGeneration)
                }
            }
            if !player.isPlaying { player.play() }
        } catch {
            Log.audio.error("Could not play audio chunk: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func bufferFinished(generation finishedGeneration: Int) {
        guard finishedGeneration == generation else { return }
        inFlight = max(0, inFlight - 1)
        guard inFlight == 0 else { return }
        analyzer?.reset()
        onLevels?([Float](repeating: 0, count: SpectrumAnalyzer.bandCount))
        onFinished?()
    }

    /// Cut playback off immediately — used when the user speaks over JARVIS.
    func stop() {
        generation &+= 1
        inFlight = 0
        player.stop()
        analyzer?.reset()
        onLevels?([Float](repeating: 0, count: SpectrumAnalyzer.bandCount))
    }

    var isPlaying: Bool { inFlight > 0 }

    // MARK: - Decoding

    /// AVAudioFile is the reliable MP3 path on macOS, and it wants a real file,
    /// so each chunk lands in a temp file that is removed as soon as it is read.
    private static func decode(_ data: Data, to target: AVAudioFormat) async throws -> AVAudioPCMBuffer {
        try await Task.detached(priority: .userInitiated) {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("jarvis-tts-\(UUID().uuidString).mp3")
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }

            let file = try AVAudioFile(forReading: url)
            let sourceFormat = file.processingFormat
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0, let source = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frames) else {
                throw NSError(domain: "ai.jarvis.macos", code: -2, userInfo: [
                    NSLocalizedDescriptionKey: "Decoded audio was empty."
                ])
            }
            try file.read(into: source)

            if sourceFormat == target { return source }

            guard let converter = AVAudioConverter(from: sourceFormat, to: target) else {
                throw NSError(domain: "ai.jarvis.macos", code: -3, userInfo: [
                    NSLocalizedDescriptionKey: "No conversion path from \(sourceFormat) to \(target)."
                ])
            }
            let ratio = target.sampleRate / sourceFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1024
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                throw NSError(domain: "ai.jarvis.macos", code: -4, userInfo: [
                    NSLocalizedDescriptionKey: "Could not allocate the output buffer."
                ])
            }

            var supplied = false
            var conversionError: NSError?
            converter.convert(to: output, error: &conversionError) { _, status in
                if supplied {
                    status.pointee = .endOfStream
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return source
            }
            if let conversionError { throw conversionError }
            return output
        }.value
    }
}
