import AppKit
import SwiftUI

/// Full-screen, transparent, click-through orb overlay.
///
/// Sits just above the desktop wallpaper and below every real window, joins all
/// Spaces, and ignores the mouse — so it is always present without ever being in
/// the way. This is the behaviour the prototype `JarvisOverlay.swift` proved out,
/// rebuilt around the Metal renderer.
@MainActor
final class OrbWindowController {

    private var window: NSWindow?
    private let engine: JarvisEngine

    init(engine: JarvisEngine) {
        self.engine = engine
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if let window {
            window.orderFront(nil)
            return
        }
        guard let screen = NSScreen.main else { return }

        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        // One level above the wallpaper: visible on an empty desktop, never
        // covering the app the user is actually in.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false

        let hosting = NSHostingView(rootView: OrbOverlayView(engine: engine))
        hosting.frame = screen.frame
        window.contentView = hosting

        window.orderFront(nil)
        self.window = window

        // Follow display changes, so the orb still fills the screen after the
        // user plugs in a monitor or changes resolution.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resizeToMainScreen() }
        }
    }

    func hide() {
        window?.orderOut(nil)
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    private func resizeToMainScreen() {
        guard let window, let screen = NSScreen.main else { return }
        window.setFrame(screen.frame, display: true)
        window.contentView?.frame = NSRect(origin: .zero, size: screen.frame.size)
    }
}
