import Foundation

/// Runs AppleScript out-of-process via `osascript`, reading the script from stdin.
///
/// Running `osascript` as a child rather than using in-process `NSAppleScript` keeps
/// slow scripts (Mail queries especially) off the main thread. TCC still attributes
/// the Automation prompt to JARVIS, because the child inherits it as the responsible
/// process.
enum AppleScript {

    enum ScriptError: LocalizedError {
        case failed(String)
        case timedOut
        case notPermitted(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message):   return message
            case .timedOut:              return "The script took too long and was cancelled."
            case .notPermitted(let app): return "JARVIS is not allowed to control \(app). Enable it under Privacy & Security › Automation."
            }
        }
    }

    /// Execute `source` and return its trimmed stdout.
    @discardableResult
    static func run(_ source: String, timeout: TimeInterval = 15) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-"]           // read the script from stdin

                let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
                process.standardInput = stdin
                process.standardOutput = stdout
                process.standardError = stderr

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: ScriptError.failed(error.localizedDescription))
                    return
                }

                stdin.fileHandleForWriting.write(Data(source.utf8))
                stdin.fileHandleForWriting.closeFile()

                // Read both pipes before waiting, so a chatty script cannot fill
                // a pipe buffer and deadlock against waitUntilExit().
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                let errData = stderr.fileHandleForReading.readDataToEndOfFile()

                let deadline = DispatchTime.now() + timeout
                let watchdog = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: deadline, execute: watchdog)
                process.waitUntilExit()
                watchdog.cancel()

                let output = String(decoding: outData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let errorText = String(decoding: errData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                guard process.terminationStatus == 0 else {
                    // -1743 is TCC refusing the Apple Event.
                    if errorText.contains("-1743") || errorText.lowercased().contains("not allowed") {
                        continuation.resume(throwing: ScriptError.notPermitted(targetApp(in: source)))
                    } else {
                        continuation.resume(throwing: ScriptError.failed(errorText.isEmpty ? "osascript failed" : errorText))
                    }
                    return
                }
                continuation.resume(returning: output)
            }
        }
    }

    /// Best-effort app name for a permission error message.
    private static func targetApp(in source: String) -> String {
        guard let range = source.range(of: #"tell application "([^"]+)""#, options: .regularExpression),
              let nameRange = source[range].range(of: #""([^"]+)""#, options: .regularExpression)
        else { return "that app" }
        return source[nameRange].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    /// Escape a Swift string for interpolation into an AppleScript literal.
    static func quote(_ text: String) -> String {
        "\"" + text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            + "\""
    }
}
