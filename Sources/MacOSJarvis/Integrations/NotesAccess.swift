import Foundation

/// Apple Notes — read and create only. Existing notes are never edited or deleted.
enum NotesAccess {

    static func create(title: String, body: String) async throws {
        let script = """
        tell application "Notes"
            tell account 1
                make new note at folder "Notes" with properties {name:\(AppleScript.quote(title)), body:\(AppleScript.quote(body))}
            end tell
        end tell
        return "created"
        """
        _ = try await AppleScript.run(script, timeout: 20)
        Log.action.info("Created Apple Note: \(title, privacy: .private)")
    }

    /// First matching note body, searched by name.
    static func read(matching term: String) async throws -> String? {
        let script = """
        tell application "Notes"
            set found to (notes whose name contains \(AppleScript.quote(term)))
            if (count of found) = 0 then return ""
            return body of item 1 of found
        end tell
        """
        let output = try await AppleScript.run(script, timeout: 20)
        guard !output.isEmpty else { return nil }
        // Note bodies come back as HTML.
        return output
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
