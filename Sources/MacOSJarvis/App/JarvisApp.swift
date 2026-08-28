import SwiftUI
import AppKit

@main
@MainActor
struct JarvisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            // The glyph is the status readout — it changes as JARVIS works.
            Image(systemName: model.engine.state.symbolName)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(
                config: model.config,
                permissions: model.permissions,
                engine: model.engine
            )
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.boot()

        if !model.config.hasCompletedOnboarding {
            model.onboarding.show()
        }
        Log.app.info("macOS JARVIS launched")
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutDown()
    }

    /// Agent apps should not quit when a window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
