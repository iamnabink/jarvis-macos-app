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
        // Not movable by background: the control bar and the transcript fill most
        // of the window, and background-dragging competes with them for clicks.
        // The transparent title bar area is still draggable, which is enough.
        window.isMovableByWindowBackground = false
        window.backgroundColor = NSColor(MarkColor.fieldEdge)
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 620, height: 520)
        // Closing the window must not destroy it — JARVIS keeps listening, and
        // reopening should bring back the same window with its conversation.
        window.isReleasedWhenClosed = false
        // An NSHostingController rather than a bare NSHostingView: assigning the
        // view directly leaves it outside the window's responder chain, so the
        // SwiftUI controls render but never receive clicks and expose nothing to
        // accessibility. The controller wires both up, and sizes to the window.
        window.contentViewController = NSHostingController(rootView: MainWindowView(model: model))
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
