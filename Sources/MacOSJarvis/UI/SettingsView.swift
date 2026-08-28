import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var config: Config
    @ObservedObject var permissions: Permissions
    @ObservedObject var engine: JarvisEngine

    var body: some View {
        TabView {
            GeneralTab(config: config)
                .tabItem { Label("General", systemImage: "gearshape") }
            KeysTab(config: config)
                .tabItem { Label("Keys", systemImage: "key") }
            PermissionsTab(permissions: permissions)
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            StatusTab(engine: engine)
                .tabItem { Label("Status", systemImage: "waveform.circle") }
        }
        .frame(width: 520, height: 430)
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var config: Config
    @State private var calendarText = ""

    var body: some View {
        Form {
            Section {
                TextField("Your name", text: $config.userName, prompt: Text(NSFullUserName()))
                    .help("JARVIS addresses you by this name.")

                TextField("Fish Audio voice ID", text: $config.fishVoiceID)
                    .font(.system(.body, design: .monospaced))
                    .help("The Fish Audio voice model. The default is the JARVIS voice.")

                TextField("Weather location", text: $config.weatherLocationLabel,
                          prompt: Text("Detected from your IP"))
            }

            Section("Calendars") {
                TextField("Accounts", text: $calendarText,
                          prompt: Text("Leave empty to read every calendar"))
                    .onChange(of: calendarText) { _, new in
                        config.calendarAccounts = new
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    }
                Text("Comma-separated. Matched against calendar or account names.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Behaviour") {
                Toggle("Show the orb overlay", isOn: $config.overlayVisible)
                Toggle("Launch at login", isOn: $config.launchAtLogin)
                    .onChange(of: config.launchAtLogin) { _, enabled in
                        LoginItem.set(enabled)
                    }
                Toggle("Let Claude Code skip permission prompts", isOn: $config.skipClaudePermissions)
                Text("The voice loop cannot answer an interactive prompt, so a permission dialog would hang the task.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { calendarText = config.calendarAccounts.joined(separator: ", ") }
    }
}

// MARK: - Keys

private struct KeysTab: View {
    @ObservedObject var config: Config
    @State private var anthropicResult: ConnectionTest?
    @State private var fishResult: ConnectionTest?
    @State private var testing = false

    var body: some View {
        Form {
            Section("Anthropic") {
                SecureField("API key", text: $config.anthropicKey, prompt: Text("sk-ant-…"))
                resultLine(anthropicResult)
            }
            Section("Fish Audio") {
                SecureField("API key", text: $config.fishKey)
                resultLine(fishResult)
                Text("Without a Fish Audio key, JARVIS falls back to the macOS system voice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Test both connections") { Task { await test() } }
                        .disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                    Spacer()
                }
            }
            Section {
                Text("Keys are stored in your login keychain, not on disk.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func resultLine(_ result: ConnectionTest?) -> some View {
        if let result {
            Label(result.message, systemImage: result.isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(result.isOK ? Color.green : Color.red)
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        anthropicResult = await AnthropicClient().testConnection()
        fishResult = await FishAudioClient().testConnection()
    }
}

// MARK: - Permissions

private struct PermissionsTab: View {
    @ObservedObject var permissions: Permissions

    var body: some View {
        Form {
            Section {
                row("Microphone", "So JARVIS can hear you", permissions.microphone, .microphone) {
                    await permissions.requestMicrophone()
                }
                row("Speech Recognition", "On-device transcription", permissions.speech, .speech) {
                    await permissions.requestSpeech()
                }
                row("Calendar", "Reading your schedule", permissions.calendar, .calendar) {
                    await permissions.requestCalendar()
                }
                row("Screen Recording", "Seeing what's on screen", permissions.screenRecording, .screenRecording) {
                    permissions.requestScreenRecording()
                }
                row("Automation", "Controlling Chrome, Mail, Notes, Terminal", permissions.automation, .automation) {
                    await permissions.requestAutomation()
                }
            } header: {
                Text("JARVIS asks only for what a request actually needs.")
            }

            Section {
                HStack {
                    Button("Re-check") { permissions.refresh() }
                    Button("Request everything") { Task { await permissions.requestAll() } }
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
    }

    private func row(
        _ title: String,
        _ subtitle: String,
        _ status: Permissions.Status,
        _ pane: Permissions.Pane,
        action: @escaping () async -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: status.symbol)
                .foregroundStyle(status.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            // Once macOS has recorded a denial it will not prompt again — the only
            // way back is System Settings.
            if status == .notDetermined {
                Button("Allow") { Task { await action() } }
            } else if !status.isGranted {
                Button("Open Settings") { Permissions.openSettings(pane) }
            } else {
                Text(status.label).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Status

private struct StatusTab: View {
    @ObservedObject var engine: JarvisEngine
    @State private var usage = ""

    var body: some View {
        Form {
            Section("Right now") {
                LabeledContent("State", value: engine.state.rawValue)
                LabeledContent("Last heard", value: engine.lastHeard.isEmpty ? "—" : engine.lastHeard)
                LabeledContent("Last spoken", value: engine.lastSpoken.isEmpty ? "—" : engine.lastSpoken)
                if engine.workMode.isActive {
                    LabeledContent("Work mode", value: engine.workMode.projectName)
                }
            }
            Section("Environment") {
                LabeledContent("Claude Code CLI", value: ClaudeCode.executable ?? "not found")
                LabeledContent("Google Chrome", value: ChromeBrowser.isInstalled ? "installed" : "not installed")
                LabeledContent("Desktop projects", value: "\(Projects.discover().count)")
                LabeledContent("Data", value: Config.supportDirectory.path)
            }
            Section("Usage this session") {
                Text(usage.isEmpty ? "—" : usage)
                    .font(.system(.caption, design: .monospaced))
            }
            Section {
                Button("Clear conversation history") { engine.clearConversation() }
            }
        }
        .formStyle(.grouped)
        .task {
            usage = await UsageLog.shared.summary
        }
    }
}

// MARK: - Login item

enum LoginItem {
    static func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.app.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
