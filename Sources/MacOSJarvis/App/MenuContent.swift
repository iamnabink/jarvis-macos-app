import SwiftUI

/// The status-bar menu.
struct MenuContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var engine: JarvisEngine

    init(model: AppModel) {
        self.model = model
        self.engine = model.engine
    }

    var body: some View {
        Group {
            statusSection
            Divider()
            controlSection
            Divider()
            workModeSection
            Divider()
            appSection
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if !model.config.isConfigured {
            Text("No API key — open Settings")
        } else if !model.permissions.essentialsGranted {
            Text("Waiting on microphone permission")
        } else {
            Text(engine.state == .idle ? "Listening" : engine.state.label.isEmpty ? "Listening" : engine.state.label)
        }

        if !engine.lastHeard.isEmpty {
            Text("Heard: \(engine.lastHeard.prefix(46))")
        }
        if !engine.errorText.isEmpty {
            Text(engine.errorText.prefix(60))
        }
    }

    @ViewBuilder
    private var controlSection: some View {
        Button("Open JARVIS") {
            model.showMainWindow()
        }
        .keyboardShortcut("j")

        Button(engine.isMuted ? "Unmute" : "Mute") {
            engine.isMuted.toggle()
        }
        .keyboardShortcut("m")

        Button(model.overlay.isVisible ? "Hide Desktop Orb" : "Show Desktop Orb") {
            model.toggleOverlay()
        }
        .keyboardShortcut("o")
    }

    @ViewBuilder
    private var workModeSection: some View {
        if engine.workMode.isActive {
            Text("Work mode: \(engine.workMode.projectName)")
            Button("Leave Work Mode") {
                Task { await engine.exitWorkMode() }
            }
        } else {
            Menu("Work Mode") {
                let projects = Projects.discover()
                if projects.isEmpty {
                    Text("No projects found on the Desktop")
                } else {
                    ForEach(projects.prefix(12), id: \.name) { project in
                        Button(project.name) {
                            Task { await engine.enterWorkMode(on: project.name) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var appSection: some View {
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")

        Button("Setup Assistant…") {
            model.onboarding.show()
        }

        // The only real quit. ⌘Q in the app menu just puts the window away —
        // see AppDelegate.applicationShouldTerminate.
        Button("Quit JARVIS") {
            model.quit()
        }
    }
}
