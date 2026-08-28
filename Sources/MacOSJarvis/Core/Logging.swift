import Foundation
import os

/// Namespaced loggers. Stream them with:
/// `log stream --predicate 'subsystem == "ai.jarvis.macos"'`
enum Log {
    private static let subsystem = "ai.jarvis.macos"

    static let app     = Logger(subsystem: subsystem, category: "app")
    static let voice   = Logger(subsystem: subsystem, category: "voice")
    static let audio   = Logger(subsystem: subsystem, category: "audio")
    static let brain   = Logger(subsystem: subsystem, category: "brain")
    static let action  = Logger(subsystem: subsystem, category: "action")
    static let system  = Logger(subsystem: subsystem, category: "system")
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let orb     = Logger(subsystem: subsystem, category: "orb")
}
