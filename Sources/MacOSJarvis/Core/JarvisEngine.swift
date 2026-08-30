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
    /// Ceiling on one merged assistant turn. Proactive lines merge into the
    /// previous reply when no user turn separates them, so without this a run of
    /// background notifications grows a single entry that rides on every request.
    private let mergedTurnLimit = 600

    /// Tier two of the memory: turns that have aged out of `history`, and the
    /// running summary they are folded into. The window alone forgets anything
    /// past the last ten exchanges, which is what made him lose the thread.
    private var sessionSummary = ""
    private var pendingSummaryInput: [AnthropicClient.Message] = []
    private var turnsSinceSummary = 0
    private var summaryInFlight = false
    private let summariseEveryTurns = 5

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
        // Before anything that can fail: on the no-keys and error paths the
        // apology is still an assistant reply, and it needs this turn in front
        // of it or it merges into the previous one and the question is lost.
        history.append(.user(transcript))
        transition(to: .thinking)

        guard await MainActor.run(body: { Config.shared.isConfigured }) else {
            await speak("My API keys aren't set, sir. Open Settings from the menu bar.")
            return
        }

        do {
            let reply = try await respond(to: transcript)
            let (speech, action) = ActionParser.extract(from: reply)

            // Speak first, act second — the reply should not wait on Chrome opening.
            // `speak` is what writes the assistant side of history, so the spoken
            // text lands there rather than the raw reply and its action tags.
            if !speech.isEmpty {
                await speak(speech)
            }

            if let action {
                if let followUp = await router.perform(action), !followUp.isEmpty {
                    await speak(followUp)
                }
            }

            // A turn that only acted still needs an assistant reply, or the next
            // user turn lands back-to-back with this one.
            if history.last?.role != "assistant" {
                history.append(.assistant("(acted without speaking)"))
            }
            trimHistory()
            updateSummaryIfDue()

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

        let system = await buildSystemPrompt(for: text)
        return try await anthropic.complete(
            system: system,
            // The window already ends with this turn — `handle` records it
            // before the request so a failure cannot drop it.
            messages: messageWindow,
            // 250, matching the web app. The persona asks for one sentence, two
            // at most; a 600-token budget made that a suggestion rather than a
            // limit and he rambled.
            maxTokens: 250
        )
    }

    /// Everything he actually says goes into the window — the greeting and any
    /// proactive line included. Leaving the greeting out is exactly why he said
    /// "good morning" twice: the model had no assistant turn showing he already
    /// had, so a fresh-looking conversation invited a fresh greeting.
    private func appendSpoken(_ text: String) {
        if let last = history.last, last.role == "assistant" {
            // A reply and its follow-up are one assistant turn, not two — the
            // API expects the roles to alternate.
            let merged = last.content + " " + text
            history[history.count - 1] = .assistant(String(merged.suffix(mergedTurnLimit)))
        } else {
            history.append(.assistant(text))
        }
    }

    /// The message window as the API wants it: first turn from the user.
    /// The greeting is an assistant turn with nothing before it, so give it a
    /// stub to hang from rather than dropping it.
    private var messageWindow: [AnthropicClient.Message] {
        guard history.first?.role == "assistant" else { return history }
        return [.user("(start of session)")] + history
    }

    private func trimHistory() {
        let excess = history.count - historyLimit
        guard excess > 0 else { return }
        // Hold on to what is rotating out — it becomes the rolling summary
        // rather than being dropped on the floor.
        pendingSummaryInput.append(contentsOf: history.prefix(excess))
        history.removeFirst(excess)
    }

    /// Fold aged-out turns into `sessionSummary`. Runs detached so the voice
    /// loop never waits on it, and only every few turns so it is one cheap
    /// Haiku call per batch rather than one per exchange.
    private func updateSummaryIfDue() {
        turnsSinceSummary += 1
        guard turnsSinceSummary >= summariseEveryTurns,
              !pendingSummaryInput.isEmpty,
              !summaryInFlight
        else { return }

        turnsSinceSummary = 0
        summaryInFlight = true
        let rotated = pendingSummaryInput
        let previous = sessionSummary
        pendingSummaryInput = []

        Task { [weak self] in
            guard let self else { return }
            defer { self.summaryInFlight = false }

            let joined = rotated
                .map { "\($0.role): \($0.content.prefix(200))" }
                .joined(separator: "\n")

            let updated = try? await self.anthropic.complete(
                system: "You maintain a running summary of a conversation. Reply with the summary only.",
                messages: [.user("""
                Update this conversation summary to include the new messages.

                Current summary: \(previous.isEmpty ? "(start of conversation)" : previous)

                New messages to incorporate:
                \(joined)

                Write an updated summary in 2-4 sentences capturing the key topics, \
                decisions, and context. Be concise.
                """)],
                maxTokens: 200
            )
            if let updated, !updated.isEmpty {
                self.sessionSummary = updated
                Log.brain.info("Session summary updated (\(rotated.count, privacy: .public) turns folded in)")
            } else {
                // Keep the batch for the next attempt rather than losing it.
                self.pendingSummaryInput.insert(contentsOf: rotated, at: 0)
            }
        }
    }

    // MARK: - Context

    /// Assemble everything JARVIS knows before each turn. Gathered concurrently —
    /// Mail in particular is slow enough to matter.
    private func buildSystemPrompt(for text: String) async -> String {
        let name = Config.shared.addressName

        async let weather   = Weather.shared.current()
        async let calendar  = CalendarAccess.promptBlock()
        async let tasks     = TaskStore.promptBlock()
        async let memories  = MemoryStore.promptBlock(matching: text)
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
            screen: await screen,
            lastResponse: lastSpoken,
            sessionSummary: sessionSummary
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
        appendSpoken(clean)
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
        sessionSummary = ""
        pendingSummaryInput.removeAll()
        turnsSinceSummary = 0
        lastHeard = ""
        lastSpoken = ""
    }
}
