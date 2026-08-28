import AppKit
import SwiftUI

/// Hosts the main window — the orb, the conversation, the controls.
///
/// Managed directly rather than as a SwiftUI `Window` scene for the same reason
/// `OnboardingWindowController` is: `openWindow` only exists inside a SwiftUI
/// environment, so `AppDelegate` cannot reach it, and a scene that the user has
/// closed once is remembered as closed and will not reopen on the next launch.
/// An `NSWindow` we own opens when we say so, every time.
@MainActor
final class MainWindowController {

    /// Used to find this window again among `NSApp.windows`.
    static let identifier = NSUserInterfaceItemIdentifier("jarvis-main")

    private var window: NSWindow?
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if let window {
            present(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = Self.identifier
        window.title = "JARVIS"
        // The orb runs edge to edge, under the traffic lights.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(MarkColor.fieldEdge)
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 620, height: 520)
        // Closing the window must not destroy it — JARVIS keeps listening, and
        // reopening should bring back the same window with its conversation.
        window.isReleasedWhenClosed = false
        // A bare `contentView = NSHostingView(...)` sizes itself to the view's
        // fitting size and stays there — on a resizable window that leaves the
        // content anchored in one corner with dead space around it. Pin it.
        let host = NSHostingView(rootView: MainWindowView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 660)
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.center()
        window.setFrameAutosaveName("JarvisMainWindow")

        self.window = window
        present(window)
        Log.app.info("Main window presented")
    }

    private func present(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func toggle() {
        isVisible ? close() : show()
    }
}
