import Foundation
import AppKit

/// Chrome control for [ACTION:BROWSE], plus page-text extraction for research.
///
/// Two paths, deliberately: Apple Events drive the user's real Chrome when they
/// asked to *see* something, and URLSession handles the quiet fetches behind
/// research, which have no business stealing focus or opening tabs.
enum ChromeBrowser {

    /// Open a URL, or run a Google search when the text is not a URL.
    @discardableResult
    static func open(_ input: String) async throws -> String {
        let url = normalise(input)
        let script = """
        tell application "Google Chrome"
            activate
            if (count of windows) = 0 then
                make new window
            end if
            tell front window
                make new tab with properties {URL:\(AppleScript.quote(url))}
            end tell
        end tell
        return \(AppleScript.quote(url))
        """
        _ = try await AppleScript.run(script)
        Log.action.info("Opened in Chrome: \(url, privacy: .public)")
        return url
    }

    /// Text of the frontmost Chrome tab — how JARVIS "reads" a page.
    static func frontTabText(maxCharacters: Int = 12_000) async throws -> String {
        let script = """
        tell application "Google Chrome"
            if (count of windows) = 0 then return ""
            tell active tab of front window
                execute javascript "document.body.innerText.slice(0, \(maxCharacters))"
            end tell
        end tell
        """
        return try await AppleScript.run(script, timeout: 20)
    }

    static func frontTabURL() async throws -> String {
        try await AppleScript.run("""
        tell application "Google Chrome"
            if (count of windows) = 0 then return ""
            return URL of active tab of front window
        end tell
        """)
    }

    /// Turn spoken input into something navigable.
    static func normalise(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { return trimmed }

        // "example.com/path" — a bare domain, not a search.
        let looksLikeDomain = trimmed.range(
            of: #"^[a-zA-Z0-9][a-zA-Z0-9-]*(\.[a-zA-Z0-9-]+)+(/\S*)?$"#,
            options: .regularExpression
        ) != nil
        if looksLikeDomain && !trimmed.contains(" ") { return "https://\(trimmed)" }

        let query = trimmed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? trimmed
        return "https://www.google.com/search?q=\(query)"
    }

    /// Chrome must be installed for [ACTION:BROWSE] to mean anything.
    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil
    }
}

/// Quiet page fetching for research — no visible browser window involved.
enum WebFetch {

    /// Fetch a URL and return readable text with the markup stripped out.
    static func text(from urlString: String, maxCharacters: Int = 20_000) async -> String? {
        guard let url = URL(string: ChromeBrowser.normalise(urlString)) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        // Plenty of sites serve a stub to an unrecognised agent.
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let html = String(decoding: data, as: UTF8.self)
            return String(stripHTML(html).prefix(maxCharacters))
        } catch {
            Log.action.error("Fetch failed for \(urlString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func stripHTML(_ html: String) -> String {
        var text = html
        for pattern in [#"(?s)<script.*?</script>"#, #"(?s)<style.*?</style>"#, #"(?s)<!--.*?-->"#, #"<[^>]+>"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
