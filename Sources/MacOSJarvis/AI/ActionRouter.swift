import Foundation

/// Executes the `[ACTION:*]` tags the model emits.
///
/// Every case returns a short spoken line, or nil when JARVIS's original reply
/// already covered it. Long-running work (builds, research, project prompts)
/// detaches and reports back through `notify`.
@MainActor
final class ActionRouter {

    /// Speak an unprompted line — used when background work finishes.
    var notify: ((String) -> Void)?
    /// Report that background work started, so the UI can show "working…".
    var onWorkStarted: (() -> Void)?

    private let anthropic: AnthropicClient
    private let workMode: WorkMode

    init(anthropic: AnthropicClient, workMode: WorkMode) {
        self.anthropic = anthropic
        self.workMode = workMode
    }

    func perform(_ action: JarvisAction) async -> String? {
        Log.action.info("Action \(action.kind.rawValue, privacy: .public): \(action.target, privacy: .private)")
        do {
            switch action.kind {
            case .browse:        return try await browse(action.target)
            case .openTerminal:  return try await openTerminal()
            case .screen:        return await describeScreen()
            case .remember:      return await remember(action)
            case .addTask:       return await addTask(action)
            case .completeTask:  return await completeTask(action)
            case .addNote:       return await addNote(action)
            case .createNote:    return try await createAppleNote(action)
            case .readNote:      return try await readAppleNote(action)
            case .build:         return await build(action.target)
            case .research:      return await research(action.target)
            case .promptProject: return await promptProject(action)
            }
        } catch {
            Log.action.error("Action failed: \(error.localizedDescription, privacy: .public)")
            return "That didn't go through, sir. \(error.localizedDescription)"
        }
    }

    // MARK: - Immediate actions

    private func browse(_ target: String) async throws -> String? {
        guard ChromeBrowser.isInstalled else {
            return "Google Chrome isn't installed, sir."
        }
        _ = try await ChromeBrowser.open(target)
        return nil   // the model already said something like "Pulled that up."
    }

    private func openTerminal() async throws -> String? {
        try await ClaudeCode.openTerminal(in: nil, runningClaude: ClaudeCode.isInstalled)
        return nil
    }

    private func describeScreen() async -> String? {
        guard ScreenAwareness.hasScreenRecordingAccess else {
            return "I need Screen Recording permission first, sir — it's in Settings."
        }
        guard let screenshot = await ScreenAwareness.screenshot() else {
            return "I couldn't capture the screen, sir."
        }
        do {
            return try await anthropic.complete(
                system: """
                You are JARVIS looking at your user's screen. Describe what he is working on \
                in ONE or TWO sentences, spoken aloud, British butler tone. No markdown. \
                Lead with the concrete thing you see.
                """,
                messages: [.user("What am I looking at?")],
                model: AnthropicClient.Model.deep,
                maxTokens: 300,
                imageBase64: screenshot
            )
        } catch {
            return "I couldn't make sense of the screen, sir."
        }
    }

    // MARK: - Storage actions

    private func remember(_ action: JarvisAction) async -> String? {
        await MemoryStore.remember(action.target)
        return nil
    }

    private func addTask(_ action: JarvisAction) async -> String? {
        // priority ||| title ||| description ||| due_date
        let fields = action.fields
        guard fields.count >= 2 else {
            await TaskStore.add(title: action.target)
            return nil
        }
        await TaskStore.add(
            title: action.field(1),
            detail: action.field(2),
            priority: fields[0].isEmpty ? "medium" : fields[0],
            dueDate: action.field(3)
        )
        return nil
    }

    private func completeTask(_ action: JarvisAction) async -> String? {
        let done = await TaskStore.complete(matching: action.target)
        return done ? nil : "I couldn't find that task, sir."
    }

    private func addNote(_ action: JarvisAction) async -> String? {
        let fields = action.fields
        await NoteStore.add(
            topic: fields.count >= 2 ? fields[0] : "general",
            content: fields.count >= 2 ? action.field(1) : action.target
        )
        return nil
    }

    private func createAppleNote(_ action: JarvisAction) async throws -> String? {
        let fields = action.fields
        let title = fields.count >= 2 ? fields[0] : "JARVIS Note"
        let body = fields.count >= 2 ? action.field(1) : action.target
        try await NotesAccess.create(title: title, body: body)
        return nil
    }

    private func readAppleNote(_ action: JarvisAction) async throws -> String? {
        guard let body = try await NotesAccess.read(matching: action.target), !body.isEmpty else {
            return "I couldn't find a note about that, sir."
        }
        // Summarise rather than read a wall of text aloud.
        let summary = try? await anthropic.complete(
            system: "Summarise this note in one or two spoken sentences. British butler tone, no markdown.",
            messages: [.user(String(body.prefix(4000)))],
            maxTokens: 200
        )
        return summary ?? String(body.prefix(300))
    }

    // MARK: - Long-running actions

    private func build(_ description: String) async -> String? {
        guard ClaudeCode.isInstalled else {
            return "The Claude Code CLI isn't installed, sir."
        }
        onWorkStarted?()
        do {
            let directory = try await ClaudeCode.build(description)
            let id = await DispatchStore.open(
                projectName: directory.lastPathComponent,
                path: directory.path,
                prompt: description
            )
            Log.action.info("Build dispatched to \(directory.path, privacy: .public) [#\(id)]")
            return nil
        } catch {
            return "I couldn't start that build, sir."
        }
    }

    /// Deep research: gather real page text, then have Opus write an HTML report.
    private func research(_ brief: String) async -> String? {
        onWorkStarted?()
        Task.detached { [weak self] in
            await self?.runResearch(brief)
        }
        return nil
    }

    private func runResearch(_ brief: String) async {
        do {
            // Pull real source material rather than asking the model to recall it.
            let searchURL = ChromeBrowser.normalise(brief)
            let sourceText = await WebFetch.text(from: searchURL) ?? ""

            let report = try await anthropic.complete(
                system: """
                You are JARVIS producing a research report. Write a complete, self-contained \
                HTML document: dark theme, system font stack, readable measure, clear headings. \
                Use only facts supported by the supplied source material; where the material is \
                thin, say so plainly rather than inventing detail. Output HTML only.
                """,
                messages: [.user("""
                Research brief: \(brief)

                Source material gathered from the web:
                \(sourceText.isEmpty ? "(none retrieved — say so in the report)" : String(sourceText.prefix(40_000)))
                """)],
                model: AnthropicClient.Model.deep,
                maxTokens: 16_000
            )

            let url = Config.supportDirectory
                .appendingPathComponent("Reports", isDirectory: true)
                .appendingPathComponent("research-\(Int(Date().timeIntervalSince1970)).html")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try report.write(to: url, atomically: true, encoding: .utf8)

            _ = try? await ChromeBrowser.open(url.absoluteString)
            await MainActor.run { self.notify?("Your research report is ready, sir.") }
        } catch {
            Log.action.error("Research failed: \(error.localizedDescription, privacy: .public)")
            await MainActor.run { self.notify?("The research didn't complete, sir.") }
        }
    }

    /// [ACTION:PROMPT_PROJECT] project ||| prompt — the most-used action.
    private func promptProject(_ action: JarvisAction) async -> String? {
        let fields = action.fields
        let spokenName = fields.first ?? action.target
        let prompt = fields.count >= 2 ? action.field(1) : "Summarise the current state of this project."

        guard let project = Projects.resolve(spokenName) else {
            return "I couldn't find a project called \(spokenName), sir."
        }
        guard ClaudeCode.isInstalled else {
            return "The Claude Code CLI isn't installed, sir."
        }

        onWorkStarted?()
        Task.detached { [weak self] in
            await self?.runProjectPrompt(project: project, prompt: prompt)
        }
        return nil
    }

    private func runProjectPrompt(project: Projects.Project, prompt: String) async {
        let id = await DispatchStore.open(
            projectName: project.name,
            path: project.url.path,
            prompt: prompt
        )
        do {
            let response = try await ClaudeCode.prompt(prompt, in: project.url)

            // Claude Code answers at length; JARVIS speaks the gist.
            let summary = (try? await anthropic.complete(
                system: """
                You are JARVIS relaying what Claude Code just reported. ONE or TWO spoken \
                sentences, British butler tone, no markdown. Lead with the concrete result.
                """,
                messages: [.user(String(response.prefix(8000)))],
                maxTokens: 200
            )) ?? "Claude Code has finished, sir."

            await DispatchStore.finish(id: id, status: "done", response: response, summary: summary)

            // Claude Code often ends by printing the dev-server URL it just started;
            // opening it saves the user hunting through the transcript for a port.
            if let match = response.range(of: #"https?://localhost:\d+"#, options: .regularExpression) {
                _ = try? await ChromeBrowser.open(String(response[match]))
            }
            await MainActor.run { self.notify?(summary) }
        } catch {
            await DispatchStore.finish(id: id, status: "failed", response: "", summary: error.localizedDescription)
            await MainActor.run { self.notify?("That project run didn't complete, sir.") }
        }
    }
}
