import Foundation

/// The four states the assistant moves through. The orb, the menu-bar icon and the
/// microphone all key off this single value.
enum JarvisState: String, Sendable {
    case idle
    case listening
    case thinking
    case speaking

    /// Status-bar glyph for each state.
    var symbolName: String {
        switch self {
        case .idle:      return "circle.dotted"
        case .listening: return "waveform"
        case .thinking:  return "circle.hexagongrid"
        case .speaking:  return "waveform.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .idle:      return ""
        case .listening: return "listening…"
        case .thinking:  return "thinking…"
        case .speaking:  return "speaking…"
        }
    }

    /// The microphone runs only when JARVIS is not talking — otherwise it
    /// transcribes its own voice straight back into the conversation.
    var microphoneShouldRun: Bool {
        self == .idle || self == .listening
    }
}
