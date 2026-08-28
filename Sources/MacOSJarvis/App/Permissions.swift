import Foundation
import AVFoundation
import Speech
import EventKit
import AppKit
import SwiftUI

/// Every TCC permission JARVIS needs, in one place: how to ask, how to check,
/// and where to send the user when macOS will no longer prompt.
@MainActor
final class Permissions: ObservableObject {

    enum Status: Equatable {
        case granted
        case denied
        case notDetermined
        case unavailable(String)

        var isGranted: Bool { self == .granted }

        var label: String {
            switch self {
            case .granted:              return "Granted"
            case .denied:               return "Denied"
            case .notDetermined:        return "Not asked yet"
            case .unavailable(let why): return why
            }
        }

        var symbol: String {
            switch self {
            case .granted:       return "checkmark.circle.fill"
            case .denied:        return "xmark.circle.fill"
            case .notDetermined: return "circle"
            case .unavailable:   return "exclamationmark.triangle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .granted:       return .green
            case .denied:        return .red
            case .notDetermined: return .secondary
            case .unavailable:   return .orange
            }
        }
    }

    @Published var microphone: Status = .notDetermined
    @Published var speech: Status = .notDetermined
    @Published var calendar: Status = .notDetermined
    @Published var screenRecording: Status = .notDetermined
    @Published var automation: Status = .notDetermined

    /// Everything the core voice loop needs. The rest degrade gracefully.
    var essentialsGranted: Bool { microphone.isGranted && speech.isGranted }

    init() { refresh() }

    // MARK: - Checking

    func refresh() {
        microphone = Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
        speech = Self.map(SFSpeechRecognizer.authorizationStatus())
        calendar = Self.mapCalendar(EKEventStore.authorizationStatus(for: .event))
        screenRecording = ScreenAwareness.hasScreenRecordingAccess ? .granted : .notDetermined
    }

    private static func map(_ status: AVAuthorizationStatus) -> Status {
        switch status {
        case .authorized:    return .granted
        case .denied:        return .denied
        case .restricted:    return .unavailable("Restricted by policy")
        case .notDetermined: return .notDetermined
        @unknown default:    return .notDetermined
        }
    }

    private static func map(_ status: SFSpeechRecognizerAuthorizationStatus) -> Status {
        switch status {
        case .authorized:    return .granted
        case .denied:        return .denied
        case .restricted:    return .unavailable("Restricted by policy")
        case .notDetermined: return .notDetermined
        @unknown default:    return .notDetermined
        }
    }

    private static func mapCalendar(_ status: EKAuthorizationStatus) -> Status {
        switch status {
        case .fullAccess:    return .granted
        case .writeOnly:     return .unavailable("Write-only — JARVIS needs full access to read your schedule")
        case .denied:        return .denied
        case .restricted:    return .unavailable("Restricted by policy")
        case .notDetermined: return .notDetermined
        @unknown default:    return .notDetermined
        }
    }

    // MARK: - Requesting

    /// Ask for everything, in the order the user will find least jarring.
    func requestAll() async {
        await requestMicrophone()
        await requestSpeech()
        await requestCalendar()
        await requestAutomation()
        requestScreenRecording()
        refresh()
    }

    func requestMicrophone() async {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
            refresh(); return
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
    }

    func requestSpeech() async {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else {
            refresh(); return
        }
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
        refresh()
    }

    func requestCalendar() async {
        guard EKEventStore.authorizationStatus(for: .event) == .notDetermined else {
            refresh(); return
        }
        _ = await CalendarAccess.requestAccess()
        refresh()
    }

    /// macOS only prompts for Automation when an Apple Event is actually sent, so
    /// this fires a harmless one at each app JARVIS drives.
    func requestAutomation() async {
        let targets = ["System Events", "Google Chrome", "Notes", "Mail", "Terminal"]
        var granted = 0
        var asked = 0

        for target in targets {
            // Only poke apps that are actually installed.
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID(for: target)) != nil
                    || target == "System Events" else { continue }
            asked += 1
            do {
                _ = try await AppleScript.run("tell application \"\(target)\" to return name", timeout: 12)
                granted += 1
            } catch {
                Log.system.info("Automation for \(target, privacy: .public) not granted: \(error.localizedDescription, privacy: .public)")
            }
        }

        automation = asked == 0 ? .unavailable("No target apps installed")
                   : granted == 0 ? .denied
                   : granted < asked ? .unavailable("\(granted) of \(asked) apps allowed")
                   : .granted
    }

    private static func bundleID(for appName: String) -> String {
        switch appName {
        case "Google Chrome": return "com.google.Chrome"
        case "Notes":         return "com.apple.Notes"
        case "Mail":          return "com.apple.mail"
        case "Terminal":      return "com.apple.Terminal"
        default:              return "com.apple.systemevents"
        }
    }

    /// Screen Recording prompts once; after that macOS only opens System Settings.
    func requestScreenRecording() {
        _ = ScreenAwareness.requestScreenRecordingAccess()
        screenRecording = ScreenAwareness.hasScreenRecordingAccess ? .granted : .denied
    }

    // MARK: - Deep links into System Settings

    enum Pane: String {
        case microphone     = "Privacy_Microphone"
        case speech         = "Privacy_SpeechRecognition"
        case calendar       = "Privacy_Calendars"
        case screenRecording = "Privacy_ScreenCapture"
        case automation     = "Privacy_Automation"
        case accessibility  = "Privacy_Accessibility"
    }

    static func openSettings(_ pane: Pane) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") else { return }
        NSWorkspace.shared.open(url)
    }
}
