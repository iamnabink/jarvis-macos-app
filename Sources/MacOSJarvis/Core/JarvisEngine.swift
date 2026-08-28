import Foundation
import SwiftUI

/// The voice loop: microphone → transcript → Claude → action → Fish Audio → speaker.
///
/// Everything runs in this process. There is no local server, no socket, and no IPC
/// hop between stages — each step is a direct call, which is what keeps the latency
/// between speaking and being answered low enough to feel conversational.
@MainActor
final class JarvisEngine: ObservableObject {

    // MARK: Published state (the UI and the orb read these)

    @Published private(set) var state: JarvisState = .idle
    @Published private(set) var statusText = ""
    @Published private(set) var lastHeard = ""
    @Published private(set) var lastSpoken = ""
    @Published private(set) var errorText = ""
    @Published var isMuted = false {
        didSet { isMuted ? recognizer.pause() : recognizer.resume() }
    }
    /// Spectrum bands driving the orb.
    @Published private(set) var levels = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)

    /// What has actually been said, both ways. The menu bar only ever had room
    /// for the last line; the main window shows the conversation.
    @Published private(set) var transcript: [Turn] = []

    struct Turn: Identifiable, Sendable {
        enum Speaker: Sendable { case user, jarvis }
        let id = UUID()
        let speaker: Speaker
        let text: String
        let at = Date()
    }

    /// Kept short — this is a conversation view, not a log. The durable record
    /// is `history` for the model and SQLite for anything worth remembering.
    private let transcriptLimit = 60

    private func record(_ speaker: Turn.Speaker, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        transcript.append(Turn(speaker: speaker, text: trimmed))
        if transcript.count > transcriptLimit {
            transcript.removeFirst(transcript.count - transcriptLimit)
        }
    }

    // MARK: Collaborators

    private let recognizer = SpeechRecognizer()
    private let player = AudioPlayer()
    private let anthropic = AnthropicClient()
    private let fish = FishAudioClient()
    let workMode = WorkMode()
    private lazy var router = ActionRouter(anthropic: anthropic, workMode: workMode)

    /// Rolling conversation history, trimmed to keep the request small.
    private var history: [AnthropicClient.Message] = []
    private let historyLimit = 20

    /// Guards against two turns overlapping if speech arrives mid-response.
    private var turnInFlight = false
    private var started = false

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true

        recognizer.onTranscript = { [weak self] text in
            Task { await self?.handle(transcript: text) }
        }
        recognizer.onPartial = { [weak self] text in
            guard let self, self.state == .idle || self.state == .listening else { return }
            self.lastHeard = text
            self.transition(to: .listening)
        }
        recognizer.onError = { [weak self] message in
            self?.show(error: message)
        }

        player.onFinished = { [weak self] in
            self?.finishSpeaking()
        }
        player.onLevels = { [weak self] bands in
            self?.levels = bands
        }

        router.notify = { [weak self] message in
            Task { await self?.speakUnprompted(message) }
        }
        router.onWorkStarted = { [weak self] in
            self?.statusText = "working…"
        }

        recognizer.start()
        transition(to: .listening)
        Task { await greet() }
    }

    func stop() {
        recognizer.stop()
        player.stop()
        started = false
        transition(to: .idle)
    }

    // MARK: - State machine

    private func transition(to next: JarvisState) {
        guard next != state else { return }
        state = next
        statusText = next.label

        // The mic runs only when JARVIS is not thinking or talking, otherwise it
        // transcribes its own voice back into the conversation.
        if next.microphoneShouldRun && !isMuted {
            recognizer.resume()
        } else {
            recognizer.pause()
        }
    }

    private func show(error message: String) {
        errorText = message
        Log.brain.error("\(message, privacy: .public)")
        Task {
            try? await Task.sleep(for: .seconds(6))
            if errorText == message { errorText = "" }
        }
    }

    // MARK: - The turn

    private func handle(transcript: String) async {
        guard !isMuted else { return }
        guard !turnInFlight else {
            Log.brain.info("Dropped an overlapping turn")
            return
        }
        turnInFlight = true
        defer { turnInFlight = false }

        // Speaking over JARVIS cancels what he was saying — interrupting should work
        // the way it does with a person.
        player.stop()
        SystemVoice.shared.stop()

        lastHeard = transcript
        record(.user, transcript)
        transition(to: .thinking)

        guard await MainActor.run(body: { Config.shared.isConfigured }) else {
            await speak("My API keys aren't set, sir. Open Settings from the menu bar.")
            return
        }

        do {
            let reply = try await respond(to: transcript)
            let (speech, action) = ActionParser.extract(from: reply)

            history.append(.user(transcript))
            history.append(.assistant(reply))
            trimHistory()

            // Speak first, act second — the reply should not wait on Chrome opening.
            if !speech.isEmpty {
                await speak(speech)
            }

            if let action {
                if let followUp = await router.perform(action), !followUp.isEmpty {
                    await speak(followUp)
                }
            }

            if speech.isEmpty && action == nil {
                transition(to: .listening)
            }
        } catch {
            show(error: error.localizedDescription)
            await speak("Something went wrong there, sir.")
        }
    }

    /// Produce the reply text — either from Claude Code (work mode) or the model.
    private func respond(to text: String) async throws -> String {
        if workMode.isActive && !WorkMode.isCasual(text) {
            statusText = "working…"
            let raw = try await workMode.send(text)

            if let match = raw.range(of: #"https?://localhost:\d+"#, options: .regularExpression) {
                _ = try? await ChromeBrowser.open(String(raw[match]))
            }
            return try await anthropic.complete(
                system: """
                You are JARVIS relaying what Claude Code just reported, in ONE or TWO spoken \
                sentences. British butler tone, no markdown, lead with the concrete result.
                """,
                messages: [.user(String(raw.prefix(8000)))],
                maxTokens: 200
            )
        }

        let system = await buildSystemPrompt()
        return try await anthropic.complete(
            system: system,
            messages: history + [.user(text)],
            maxTokens: 600
        )
    }

    private func trimHistory() {
        if history.count > historyLimit {
            history.removeFirst(history.count - historyLimit)
        }
    }

    // MARK: - Context

    /// Assemble everything JARVIS knows before each turn. Gathered concurrently —
    /// Mail in particular is slow enough to matter.
    private func buildSystemPrompt() async -> String {
        let name = Config.shared.addressName

        async let weather   = Weather.shared.current()
        async let calendar  = CalendarAccess.promptBlock()
        async let tasks     = TaskStore.promptBlock()
        async let memories  = MemoryStore.promptBlock()
        async let dispatches = DispatchStore.promptBlock()
        async let screen    = ScreenAwareness.promptBlock()

        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a"

        return SystemPrompt.build(.init(
            userName: name,
            currentTime: formatter.string(from: Date()),
            weather: await weather,
            calendar: await calendar,
            tasks: await tasks,
            memories: await memories,
            dispatches: await dispatches,
            projects: Projects.promptBlock(),
            screen: await screen
        ))
    }

    // MARK: - Speech out

    private func speak(_ text: String) async {
        let clean = SpeechText.clean(text)
        guard !clean.isEmpty else {
            transition(to: .listening)
            return
        }

        lastSpoken = clean
        record(.jarvis, clean)
        Log.brain.info("JARVIS: \(clean, privacy: .private)")
        transition(to: .speaking)

        if let audio = await fish.synthesize(clean) {
            await player.enqueue(data: audio)
        } else {
            // No Fish key, or the service failed — the system voice keeps him audible.
            SystemVoice.shared.speak(clean)
            await waitForSystemVoice()
            finishSpeaking()
        }
    }

    /// Proactive line from finished background work.
    private func speakUnprompted(_ text: String) async {
        guard !turnInFlight else { return }
        statusText = ""
        await speak(text)
    }

    private func waitForSystemVoice() async {
        while SystemVoice.shared.isSpeaking {
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private func finishSpeaking() {
        statusText = ""
        transition(to: .listening)
    }

    // MARK: - Greeting

    private func greet() async {
        guard Config.shared.isConfigured else {
            show(error: "Add your API keys in Settings to bring JARVIS online.")
            return
        }
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "morning" : (hour < 18 ? "afternoon" : "evening")
        let name = Config.shared.addressName

        var line = "Good \(part), \(name). All systems online."
        // Lead with the schedule when there is one — the useful thing first.
        let events = await CalendarAccess.events(withinDays: 1)
        if let next = events.first(where: { $0.start > Date() }) {
            line = "Good \(part), \(name). \(next.title) at \(next.spokenTime)."
        }
        await speak(line)
    }

    // MARK: - Menu commands

    func enterWorkMode(on projectName: String? = nil) async {
        let project = projectName.flatMap { Projects.resolve($0) }
            ?? Projects.resolve("macos-jarvis")
            ?? Projects.discover().first
        guard let project else {
            await speak("I couldn't find a project to work in, sir.")
            return
        }
        workMode.start(in: project)
        await speak("Work mode active in \(project.name), sir.")
    }

    func exitWorkMode() async {
        guard workMode.isActive else { return }
        workMode.stop()
        await speak("Back to conversation mode, sir.")
    }

    func clearConversation() {
        history.removeAll()
        transcript.removeAll()
        lastHeard = ""
        lastSpoken = ""
    }
}
