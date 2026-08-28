import SwiftUI

/// First-run flow: keys, then permissions, then done.
struct OnboardingView: View {
    @ObservedObject var config: Config
    @ObservedObject var permissions: Permissions
    var onFinish: () -> Void

    @State private var step = 0
    @State private var requesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            Divider()

            Group {
                switch step {
                case 0: keysStep
                case 1: permissionsStep
                default: doneStep
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()
            footer
        }
        .padding(26)
        .frame(width: 520, height: 440)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(Color(red: 0.298, green: 0.659, blue: 0.910))
            VStack(alignment: .leading, spacing: 2) {
                Text("macOS JARVIS").font(.title2.weight(.semibold))
                Text("Just A Rather Very Intelligent System")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var keysStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Two keys and JARVIS can talk.").font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Anthropic API key").font(.subheadline)
                SecureField("sk-ant-…", text: $config.anthropicKey)
                Link("console.anthropic.com", destination: URL(string: "https://console.anthropic.com/")!)
                    .font(.caption)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Fish Audio API key").font(.subheadline)
                SecureField("Optional — the system voice fills in", text: $config.fishKey)
                Link("fish.audio", destination: URL(string: "https://fish.audio/")!)
                    .font(.caption)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("What should JARVIS call you?").font(.subheadline)
                TextField(NSFullUserName(), text: $config.userName)
            }
            Text("Keys go to your login keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("JARVIS needs your permission.").font(.headline)
            Text("macOS asks once per capability. Microphone and Speech Recognition are required; the rest unlock individual features.")
                .font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                permissionRow("Microphone", "hear you", permissions.microphone)
                permissionRow("Speech Recognition", "understand you", permissions.speech)
                permissionRow("Calendar", "read your schedule", permissions.calendar)
                permissionRow("Screen Recording", "see your screen", permissions.screenRecording)
                permissionRow("Automation", "drive Chrome, Mail, Notes, Terminal", permissions.automation)
            }
            .padding(.top, 4)

            if requesting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Answer each prompt as it appears…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func permissionRow(_ title: String, _ purpose: String, _ status: Permissions.Status) -> some View {
        HStack(spacing: 8) {
            Image(systemName: status.symbol).foregroundStyle(status.tint)
            Text(title).font(.callout)
            Text("— to \(purpose)").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("JARVIS is online.").font(.headline)
            Text("He lives in the menu bar and listens continuously. Just speak.")
                .font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                bullet("The menu-bar icon shows what he is doing")
                bullet("The orb overlay reacts to his voice — toggle it from the menu")
                bullet("Mute from the menu when you need quiet")
                bullet("Try: \"What's on my schedule?\" or \"Open GitHub\"")
            }
            .padding(.top, 4)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•").foregroundStyle(.secondary)
            Text(text).font(.callout)
        }
    }

    private var footer: some View {
        HStack {
            if step > 0 {
                Button("Back") { step -= 1 }
            }
            Spacer()
            switch step {
            case 0:
                Button("Continue") { step = 1 }
                    .keyboardShortcut(.defaultAction)
                    .disabled(config.anthropicKey.isEmpty)
            case 1:
                Button("Grant permissions") {
                    Task {
                        requesting = true
                        await permissions.requestAll()
                        requesting = false
                        step = 2
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(requesting)
            default:
                Button("Start listening") {
                    config.hasCompletedOnboarding = true
                    onFinish()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
