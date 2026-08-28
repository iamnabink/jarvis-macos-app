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

    /// Bring any of the app's ordinary windows forward. A menu-bar agent has no
    /// Dock icon, so nothing else will do it for the user.
    func focusWindows() {
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeKey && window.isVisible {
            window.orderFrontRegardless()
        }
    }

    func toggleOverlay() {
        overlay.toggle()
        config.overlayVisible = overlay.isVisible
    }

    func shutDown() {
        engine.stop()
    }
}
