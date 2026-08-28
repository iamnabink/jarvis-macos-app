import Foundation

/// Work Mode — JARVIS becomes Claude Code's voice for one project.
///
/// While active, everything he says (other than small talk) is routed to
/// `claude -p` in the project directory and the answer is spoken back.
@MainActor
final class WorkMode: ObservableObject {

    @Published private(set) var isActive = false
    @Published private(set) var projectName = ""

    private var directory: URL?
    private var messageCount = 0

    func start(in project: Projects.Project) {
        directory = project.url
        projectName = project.name
        messageCount = 0
        isActive = true
        Log.action.info("Work mode active in \(project.name, privacy: .public)")
    }

    func stop() {
        isActive = false
        directory = nil
        projectName = ""
        messageCount = 0
    }

    /// Send a turn to Claude Code. Returns its raw response.
    func send(_ text: String) async throws -> String {
        guard let directory else {
            throw AppleScript.ScriptError.failed("Work mode is not active.")
        }
        messageCount += 1

        // `--continue` keeps the same Claude Code session across turns, so the
        // conversation in that project actually accumulates.
        var response = try await ClaudeCode.prompt(
            messageCount == 1 ? text : "--continue-marker\n\(text)",
            in: directory
        )

        // Claude Code sometimes stalls on clarifying questions. The voice loop
        // cannot usefully answer those, so push it once toward doing the work.
        if messageCount >= 2, Self.isStalling(response) {
            Log.action.info("Claude Code is stalling — pushing it to build")
            let pushed = try? await ClaudeCode.prompt(
                """
                Stop asking questions. Use your best judgement and start building now. \
                Write the actual code files. Go with the simplest reasonable approach.
                """,
                in: directory
            )
            if let pushed, !pushed.isEmpty { response = pushed }
        }
        return response
    }

    private static let stallPhrases = [
        "which option", "would you prefer", "would you like me to",
        "before i proceed", "before proceeding", "should i",
        "do you want me to", "let me know", "please confirm",
        "which approach", "what would you",
    ]

    private static func isStalling(_ response: String) -> Bool {
        let lowered = response.lowercased()
        return stallPhrases.contains { lowered.contains($0) }
    }

    /// Small talk should not be shipped off to Claude Code.
    static func isCasual(_ text: String) -> Bool {
        let lowered = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lowered.count < 60 else { return false }
        let casual = [
            "thanks", "thank you", "cheers", "nice", "cool", "great",
            "what time", "how are you", "hello", "hey jarvis", "are you there",
            "what's the weather", "never mind", "nothing",
        ]
        return casual.contains { lowered.contains($0) }
    }
}
