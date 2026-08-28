import Foundation

/// Result of a Settings-panel credential probe.
enum ConnectionTest: Equatable {
    case ok
    case failed(String)

    var isOK: Bool { self == .ok }
    var message: String {
        switch self {
        case .ok: return "Connected"
        case .failed(let reason): return reason
        }
    }
}
