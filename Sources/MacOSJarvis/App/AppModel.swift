import SwiftUI
import AppKit

/// Everything long-lived the app owns. One place so the scenes, the menu, and
/// the overlay all observe the same objects.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let config = Config.shared
    let permissions = Permissions()
    let engine = JarvisEngine()
    private(set) lazy var overlay = OrbWindowController(engine: engine)
    private(set) lazy var mainWindow = MainWindowController(model: self)
    private(set) lazy var onboarding = OnboardingWindowController(
        config: config,
        permissions: permissions
    ) { [weak self] in
        self?.startListening()
    }

    private init() {}

    /// Called once the app has finished launching.
    func boot() {
        if config.overlayVisible { overlay.show() }
        showMainWindow()

        guard config.hasCompletedOnboarding else {
            // Onboarding drives the first-run permission prompts; starting the
            // mic before they are answered would just fail.
            return
        }
        startListening()
    }

    func startListening() {
        permissions.refresh()
        guard permissions.essentialsGranted else {
            Log.app.info("Waiting on microphone/speech permission before listening")
            return
        }
        engine.start()
    }

    /// Bring any of the app's ordinary windows forward.
    func focusWindows() {
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeKey && window.isVisible {
            window.orderFrontRegardless()
        }
    }

    // MARK: - Main window

    /// Show the main window, whether it is closed, buried, or already in front.
    /// The Dock icon, the menu item and launch all come through here.
    func showMainWindow() {
        mainWindow.show()
    }

    // MARK: - Quitting

    /// Set only by the menu-bar "Quit JARVIS" item. Everything else that looks
    /// like quitting — ⌘Q, the app menu, closing the window — is a request to
    /// get out of the way, not to stop listening.
    private(set) var isQuittingDeliberately = false

    /// The one real quit. Called from the menu-bar item.
    func quit() {
        isQuittingDeliberately = true
        NSApp.terminate(nil)
    }

    /// Step back to being a menu-bar agent: window away, app hidden, JARVIS
    /// still listening behind it.
    func retreatToMenuBar() {
        mainWindow.close()
        NSApp.hide(nil)
    }

    func toggleOverlay() {
        overlay.toggle()
        config.overlayVisible = overlay.isVisible
    }

    func shutDown() {
        engine.stop()
    }
}
