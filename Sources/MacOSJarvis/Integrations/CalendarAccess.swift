import Foundation
import EventKit

/// Apple Calendar via EventKit.
///
/// EventKit rather than AppleScript: structured results, no `osascript` round trip,
/// and a proper TCC prompt the user can reason about.
enum CalendarAccess {

    private static let store = EKEventStore()

    static var authorization: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    @discardableResult
    static func requestAccess() async -> Bool {
        do {
            return try await store.requestFullAccessToEvents()
        } catch {
            Log.system.error("Calendar access request failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    struct Event {
        let title: String
        let start: Date
        let end: Date
        let location: String
        let isAllDay: Bool
        let calendar: String

        var spokenTime: String {
            if isAllDay { return "all day" }
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: start)
        }
    }

    /// Events between now and `days` ahead. Honours the calendar allow-list when set.
    static func events(withinDays days: Int = 1) async -> [Event] {
        guard authorization == .fullAccess else { return [] }

        let calendar = Calendar.current
        let start = Date()
        guard let end = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: start)) else {
            return []
        }

        let allowed = await MainActor.run { Config.shared.calendarAccounts }
        var calendars = store.calendars(for: .event)
        if !allowed.isEmpty {
            // Match on the calendar title or its source (account) name.
            calendars = calendars.filter { calendar in
                allowed.contains { needle in
                    calendar.title.localizedCaseInsensitiveContains(needle)
                        || calendar.source.title.localizedCaseInsensitiveContains(needle)
                }
            }
            if calendars.isEmpty { calendars = store.calendars(for: .event) }
        }

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map {
                Event(title: $0.title ?? "Untitled", start: $0.startDate, end: $0.endDate,
                      location: $0.location ?? "", isAllDay: $0.isAllDay, calendar: $0.calendar.title)
            }
    }

    /// The CALENDAR block for the system prompt.
    static func promptBlock() async -> String {
        guard authorization == .fullAccess else {
            return "\nCALENDAR: not authorised — he must grant Calendar access in Settings.\n"
        }
        let today = await events(withinDays: 1)
        guard !today.isEmpty else { return "\nHIS CALENDAR TODAY: nothing scheduled.\n" }
        let lines = today.prefix(10).map { event in
            let place = event.location.isEmpty ? "" : " at \(event.location)"
            return "- \(event.spokenTime): \(event.title)\(place)"
        }.joined(separator: "\n")
        return "\nHIS CALENDAR TODAY:\n\(lines)\n"
    }
}
