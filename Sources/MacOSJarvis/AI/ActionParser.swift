import Foundation

/// One `[ACTION:X] payload` tag pulled off the end of a model response.
struct JarvisAction: Equatable {
    enum Kind: String, CaseIterable {
        case build          = "BUILD"
        case browse         = "BROWSE"
        case research       = "RESEARCH"
        case openTerminal   = "OPEN_TERMINAL"
        case promptProject  = "PROMPT_PROJECT"
        case addTask        = "ADD_TASK"
        case addNote        = "ADD_NOTE"
        case completeTask   = "COMPLETE_TASK"
        case remember       = "REMEMBER"
        case createNote     = "CREATE_NOTE"
        case readNote       = "READ_NOTE"
        case screen         = "SCREEN"
    }

    let kind: Kind
    let target: String

    /// Several actions pack multiple fields into `a ||| b ||| c`.
    var fields: [String] {
        target.components(separatedBy: "|||").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func field(_ index: Int) -> String {
        let parts = fields
        return index < parts.count ? parts[index] : ""
    }
}

enum ActionParser {

    /// Split a model response into the words JARVIS should speak and the action to
    /// run. The tag and everything after it is the payload; everything before it is
    /// speech.
    static func extract(from response: String) -> (speech: String, action: JarvisAction?) {
        let names = JarvisAction.Kind.allCases.map(\.rawValue).joined(separator: "|")
        let pattern = "\\[ACTION:(\(names))\\]\\s*([\\s\\S]*)$"

        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: response,
                  range: NSRange(response.startIndex..., in: response)
              ),
              let kindRange = Range(match.range(at: 1), in: response),
              let tagRange = Range(match.range(at: 0), in: response),
              let kind = JarvisAction.Kind(rawValue: String(response[kindRange]))
        else {
            return (response.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }

        let target = Range(match.range(at: 2), in: response)
            .map { String(response[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let speech = String(response[response.startIndex..<tagRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (speech, JarvisAction(kind: kind, target: target))
    }
}

/// Markdown never survives to the speaker. Ported from `strip_markdown_for_tts`.
enum SpeechText {

    private static let bannedPhrases = [
        "my apologies", "i apologize", "absolutely", "great question",
        "i'd be happy to", "of course", "how can i help",
        "is there anything else", "i should clarify", "let me know if",
        "feel free to",
    ]

    static func clean(_ text: String) -> String {
        var result = text

        result = replace(result, #"```[\s\S]*?```"#, with: "")           // fenced code
        result = result.replacingOccurrences(of: "`", with: "")          // inline code
        result = result.replacingOccurrences(of: "**", with: "")
        result = result.replacingOccurrences(of: "*", with: "")
        result = replace(result, #"(?m)^#{1,6}\s*"#, with: "")           // headings
        result = replace(result, #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1") // links → label
        result = replace(result, #"(?m)^\s*[-*+]\s+"#, with: "")         // bullets
        result = replace(result, #"(?m)^\s*\d+\.\s+"#, with: "")         // numbered lists
        result = replace(result, #"\n{2,}"#, with: ". ")
        result = result.replacingOccurrences(of: "\n", with: " ")
        result = replace(result, #"\s{2,}"#, with: " ")

        result = stripBannedPhrases(from: result)

        return result
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",—- "))
    }

    private static func stripBannedPhrases(from text: String) -> String {
        var result = text
        for phrase in bannedPhrases {
            while let range = result.range(of: phrase, options: .caseInsensitive) {
                var end = range.upperBound
                // Take the trailing comma or dash the phrase was leaning on.
                if end < result.endIndex, " ,—-".contains(result[end]) {
                    end = result.index(after: end)
                }
                result.removeSubrange(range.lowerBound..<end)
            }
        }
        return result
    }

    private static func replace(_ text: String, _ pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }
}
