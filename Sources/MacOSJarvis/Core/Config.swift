import Foundation
import Combine

/// App-wide settings. Secrets go to the Keychain, preferences to UserDefaults.
/// Replaces the `.env` file plus the `/api/settings/*` endpoints of the server build.
@MainActor
final class Config: ObservableObject {
    static let shared = Config()

    // MARK: Secrets (Keychain)

    @Published var anthropicKey: String {
        didSet { Keychain.set(anthropicKey, for: "anthropic_api_key") }
    }
    @Published var fishKey: String {
        didSet { Keychain.set(fishKey, for: "fish_api_key") }
    }

    // MARK: Preferences (UserDefaults)

    @Published var userName: String {
        didSet { defaults.set(userName, forKey: "userName") }
    }
    /// Fish Audio voice model. Defaults to the JARVIS voice.
    @Published var fishVoiceID: String {
        didSet { defaults.set(fishVoiceID, forKey: "fishVoiceID") }
    }
    /// Empty means "every calendar", matching the old CALENDAR_ACCOUNTS behaviour.
    @Published var calendarAccounts: [String] {
        didSet { defaults.set(calendarAccounts, forKey: "calendarAccounts") }
    }
    /// The voice loop cannot answer an interactive permission prompt, so the
    /// spawned `claude` CLI skips them by default — same rationale as before.
    @Published var skipClaudePermissions: Bool {
        didSet { defaults.set(skipClaudePermissions, forKey: "skipClaudePermissions") }
    }
    @Published var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: "launchAtLogin") }
    }
    /// Show the full-screen click-through orb overlay.
    @Published var overlayVisible: Bool {
        didSet { defaults.set(overlayVisible, forKey: "overlayVisible") }
    }
    @Published var weatherLocationLabel: String {
        didSet { defaults.set(weatherLocationLabel, forKey: "weatherLocationLabel") }
    }
    @Published var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: "hasCompletedOnboarding") }
    }

    private let defaults = UserDefaults.standard

    private init() {
        anthropicKey = Keychain.get("anthropic_api_key") ?? ""
        fishKey      = Keychain.get("fish_api_key") ?? ""

        userName              = defaults.string(forKey: "userName") ?? ""
        fishVoiceID           = defaults.string(forKey: "fishVoiceID") ?? Config.defaultVoiceID
        calendarAccounts      = defaults.stringArray(forKey: "calendarAccounts") ?? []
        skipClaudePermissions = defaults.object(forKey: "skipClaudePermissions") as? Bool ?? true
        launchAtLogin         = defaults.bool(forKey: "launchAtLogin")
        overlayVisible        = defaults.object(forKey: "overlayVisible") as? Bool ?? true
        weatherLocationLabel  = defaults.string(forKey: "weatherLocationLabel") ?? ""
        hasCompletedOnboarding = defaults.bool(forKey: "hasCompletedOnboarding")
    }

    static let defaultVoiceID = "612b878b113047d9a770c069c8b4fdfe"

    /// Both keys present — the app can hold a conversation.
    var isConfigured: Bool { !anthropicKey.isEmpty && !fishKey.isEmpty }

    /// Where the SQLite store and generated reports live.
    nonisolated static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("macOS JARVIS", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Name JARVIS addresses you by. Falls back to the macOS full name, then "sir".
    var addressName: String {
        if !userName.isEmpty { return userName }
        let full = NSFullUserName()
        return full.isEmpty ? "sir" : full.split(separator: " ").first.map(String.init) ?? full
    }
}
