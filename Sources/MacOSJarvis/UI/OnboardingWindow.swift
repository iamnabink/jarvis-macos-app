import AppKit
import SwiftUI

/// Hosts the first-run flow in a real window.
///
/// A `Window` scene cannot be opened from `AppDelegate` — `openWindow` only
/// exists inside a SwiftUI environment — and a menu-bar agent has no Dock icon
/// to fall back on, so the setup window is managed directly.
@MainActor
final class OnboardingWindowController {

    private var window: NSWindow?
    private let config: Config
    private let permissions: Permissions
    private let onFinish: () -> Void

    init(config: Config, permissions: Permissions, onFinish: @escaping () -> Void) {
        self.config = config
        self.permissions = permissions
        self.onFinish = onFinish
    }

    func show() {
        if let window {
            present(window)
            return
        }

        let view = OnboardingView(config: config, permissions: permissions) { [weak self] in
            self?.onFinish()
            self?.close()
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 440),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to JARVIS"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.center()

        self.window = window
        present(window)
        Log.app.info("Setup window presented")
    }

    /// A menu-bar agent is not the active app, and since macOS 14 it cannot simply
    /// take focus — an ordinary `makeKeyAndOrderFront` leaves the setup window
    /// buried behind whatever the user is actually using. Floating above the
    /// normal window level is what makes it land in front.
    private func present(_ window: NSWindow) {
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func close() {
        window?.close()
    }
}
