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
            // The mark, as a template image — the same aperture as the app icon,
            // reduced for 18pt and tinted by AppKit to match the menu bar. It is
            // still the status readout: the glyph changes with the state.
            Image(nsImage: StatusIcon.image(for: model.engine.state))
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
        // A regular app: Dock icon, app menu, and the ability to take focus.
        // The menu-bar item stays — it is how you reach JARVIS without the
        // window — but it is no longer the only way in.
        NSApp.setActivationPolicy(.regular)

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

    /// JARVIS is both a windowed app and a menu-bar agent, and ⌘Q means the
    /// former should go away — not that the latter should stop listening. So the
    /// app menu's Quit closes the window and hides the app, and only the
    /// menu-bar item's "Quit JARVIS" actually terminates.
    ///
    /// The exception is the system asking: logging out or shutting down must not
    /// be blocked by us, or macOS reports that JARVIS cancelled it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppModel.shared.isQuittingDeliberately || isSystemInitiated {
            return .terminateNow
        }
        AppModel.shared.retreatToMenuBar()
        return .terminateCancel
    }

    /// A quit from loginwindow carries a `'why?'` reason attribute — `'logo'`,
    /// `'rest'`, `'shut'` and friends. ⌘Q from the app menu carries nothing.
    private var isSystemInitiated: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEQuitApplication else { return false }
        return event.attributeDescriptor(forKeyword: AEKeyword(0x7768793F)) != nil  // 'why?'
    }

    /// Closing the window puts JARVIS back in the menu bar; it does not stop him
    /// listening, and it does not quit.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon brings the window back.
    ///
    /// `hasVisibleWindows` is no use to us: the desktop orb is a visible window,
    /// so it is always true even when every window the user can actually click
    /// on is closed. Just show the main window — that is what the click meant.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppModel.shared.showMainWindow()
        return true
    }
}
