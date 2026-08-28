import Foundation

/// Spawning Claude Code — both the visible Terminal session and the headless
/// `claude -p` calls JARVIS reads back and speaks.
enum ClaudeCode {

    static let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")

    /// A GUI app inherits almost no PATH, so the CLI has to be found explicitly.
    static let executable: String? = {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/local/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path,
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        // Fall back to asking a login shell, which does source the user's profile.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }()

    static var isInstalled: Bool { executable != nil }

    // MARK: - Headless

    /// Run `claude -p` in `directory` and return what it said.
    ///
    /// This is the path behind [ACTION:PROMPT_PROJECT] — JARVIS reads Claude Code's
    /// answer and speaks a summary of it.
    static func prompt(_ text: String, in directory: URL, timeout: TimeInterval = 300) async throws -> String {
        guard let executable else {
            throw AppleScript.ScriptError.failed("The Claude Code CLI is not installed.")
        }
        let skipPermissions = await MainActor.run { Config.shared.skipClaudePermissions }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                var arguments = ["-p", text]
                // The voice loop cannot answer an interactive prompt, so a
                // permission dialog would simply hang the subprocess forever.
                if skipPermissions { arguments.append("--dangerously-skip-permissions") }
                process.arguments = arguments
                process.currentDirectoryURL = directory

                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = "\(environment["PATH"] ?? "")" +
                    ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                process.environment = environment

                let stdout = Pipe(), stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr

                do { try process.run() } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let watchdog = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                let errData = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                watchdog.cancel()

                let output = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if output.isEmpty, process.terminationStatus != 0 {
                    let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: AppleScript.ScriptError.failed(
                        message.isEmpty ? "Claude Code exited with status \(process.terminationStatus)." : message
                    ))
                    return
                }
                continuation.resume(returning: output)
            }
        }
    }

    // MARK: - Visible Terminal

    /// Open Terminal at `directory` and start an interactive Claude Code session,
    /// so the user can watch — and take over — the work.
    static func openTerminal(in directory: URL? = nil, runningClaude: Bool = true) async throws {
        let skipPermissions = await MainActor.run { Config.shared.skipClaudePermissions }
        let flag = skipPermissions ? " --dangerously-skip-permissions" : ""

        let command: String
        if let directory {
            let base = "cd \(shellQuote(directory.path))"
            command = runningClaude ? "\(base) && claude\(flag)" : base
        } else {
            command = runningClaude ? "claude\(flag)" : ""
        }

        let script = command.isEmpty
            ? """
              tell application "Terminal"
                  activate
                  do script ""
              end tell
              """
            : """
              tell application "Terminal"
                  activate
                  do script \(AppleScript.quote(command))
              end tell
              """
        _ = try await AppleScript.run(script)
        Log.action.info("Opened Terminal: \(command, privacy: .public)")
    }

    /// Create a Desktop project folder and start Claude Code building in it.
    static func build(_ description: String) async throws -> URL {
        let name = slug(from: description)
        let directory = desktop.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Claude Code reads CLAUDE.md on startup, so the brief is waiting for it.
        let brief = """
        # Build Brief

        \(description)

        Build this completely. Make reasonable choices without asking; default to
        React + Tailwind for web work. When the app runs, print the local URL.
        """
        try brief.write(
            to: directory.appendingPathComponent("CLAUDE.md"),
            atomically: true,
            encoding: .utf8
        )

        try await openTerminal(in: directory, runningClaude: true)
        return directory
    }

    private static func slug(from text: String) -> String {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .prefix(4)
        let base = words.joined(separator: "-")
        return base.isEmpty ? "jarvis-project" : base
    }

    private static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Desktop project discovery, so [ACTION:PROMPT_PROJECT] can resolve a spoken name.
enum Projects {

    struct Project {
        let name: String
        let url: URL
        let isGitRepository: Bool
    }

    static func discover() -> [Project] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: ClaudeCode.desktop,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return entries.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
            let isRepo = fileManager.fileExists(atPath: url.appendingPathComponent(".git").path)
            // A folder is a "project" if it is a repo or carries a project marker.
            let markers = ["package.json", "Package.swift", "pyproject.toml", "CLAUDE.md", "Cargo.toml", "go.mod"]
            let hasMarker = markers.contains { fileManager.fileExists(atPath: url.appendingPathComponent($0).path) }
            guard isRepo || hasMarker else { return nil }
            return Project(name: url.lastPathComponent, url: url, isGitRepository: isRepo)
        }
    }

    /// Resolve a spoken project name ("the client engine") to a folder.
    static func resolve(_ spoken: String) -> Project? {
        let projects = discover()
        let needle = spoken.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !needle.isEmpty else { return nil }

        // Score by how many spoken words appear in the folder name.
        let scored = projects.map { project -> (Projects.Project, Int) in
            let name = project.name.lowercased()
            let hits = needle.filter { name.contains($0) }.count
            return (project, hits)
        }
        return scored.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }

    static func promptBlock() -> String {
        let projects = discover()
        guard !projects.isEmpty else { return "" }
        let names = projects.prefix(20).map(\.name).joined(separator: ", ")
        return "\nHIS DESKTOP PROJECTS: \(names)\n"
    }
}
