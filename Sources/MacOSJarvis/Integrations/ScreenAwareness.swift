import Foundation
import AppKit
import CoreGraphics

/// "What's on my screen?" — the window list plus real screenshot vision.
enum ScreenAwareness {

    struct Window {
        let app: String
        let title: String
        let isFrontmost: Bool
    }

    // MARK: - Permission

    static var hasScreenRecordingAccess: Bool { CGPreflightScreenCaptureAccess() }

    /// Prompts the first time; afterwards macOS only re-opens System Settings.
    @discardableResult
    static func requestScreenRecordingAccess() -> Bool { CGRequestScreenCaptureAccess() }

    // MARK: - Window list

    /// Visible windows, via System Events. Cheap and text-only — used for context
    /// on every turn, where a full screenshot would be wasteful.
    static func windows() async -> [Window] {
        let script = """
        set windowList to ""
        tell application "System Events"
            set frontApp to name of first application process whose frontmost is true
            set visibleApps to every application process whose visible is true
            repeat with proc in visibleApps
                set appName to name of proc
                try
                    repeat with w in (windows of proc)
                        try
                            set winTitle to name of w
                            if winTitle is not "" and winTitle is not missing value then
                                set windowList to windowList & appName & "|||" & winTitle & "|||" & (appName = frontApp) & linefeed
                            end if
                        end try
                    end repeat
                end try
            end repeat
        end tell
        return windowList
        """
        guard let output = try? await AppleScript.run(script, timeout: 10) else { return [] }
        return output.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: "|||")
            guard parts.count >= 3 else { return nil }
            return Window(app: parts[0], title: parts[1], isFrontmost: parts[2] == "true")
        }
    }

    /// The compact SCREEN block for the system prompt.
    static func promptBlock() async -> String {
        let open = await windows()
        guard !open.isEmpty else { return "" }

        let front = open.first(where: \.isFrontmost)
        // One line per app, so a browser with 30 tabs cannot swamp the prompt.
        var byApp: [String: Int] = [:]
        for window in open { byApp[window.app, default: 0] += 1 }
        let apps = byApp
            .sorted { $0.value > $1.value }
            .prefix(10)
            .map { "\($0.key) (\($0.value))" }
            .joined(separator: ", ")

        var block = "\nWHAT IS OPEN ON HIS SCREEN: \(apps)\n"
        if let front { block += "Frontmost: \(front.app) — \(front.title)\n" }
        return block
    }

    // MARK: - Screenshot vision

    /// Base64 PNG of the main display, downscaled so it does not dominate the request.
    static func screenshot() async -> String? {
        guard hasScreenRecordingAccess else {
            Log.system.warning("Screen Recording permission not granted")
            return nil
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jarvis-screen-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-t", "png", url.path]   // -x = no shutter sound
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Log.system.error("screencapture failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard process.terminationStatus == 0,
              let image = NSImage(contentsOf: url),
              let downscaled = downscale(image, maxWidth: 1440)
        else { return nil }
        return downscaled.base64EncodedString()
    }

    /// Vision models do not need a 6K retina capture; this keeps the request small.
    private static func downscale(_ image: NSImage, maxWidth: CGFloat) -> Data? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = CGFloat(source.width), height = CGFloat(source.height)
        let scale = min(1, maxWidth / width)
        let targetWidth = Int(width * scale), targetHeight = Int(height * scale)

        guard let context = CGContext(
            data: nil, width: targetWidth, height: targetHeight,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let scaled = context.makeImage() else { return nil }

        let representation = NSBitmapImageRep(cgImage: scaled)
        return representation.representation(using: .png, properties: [:])
    }
}
