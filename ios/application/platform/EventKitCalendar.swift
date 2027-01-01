import DeappjeCore
import EventKit
import Foundation

/// The phone's calendar through EventKit: one calendar per group, found
/// again by the identifier kept in the app's preferences; a copy carries
/// the core's entry key in its URL (`deappje://calendar/<key>`), which is
/// how it is found, replaced and removed.
@MainActor
public final class EventKitCalendar: DeviceCalendar {
    private let store = EKEventStore()
    private let preferences: PreferenceStore

    public init(preferences: PreferenceStore) {
        self.preferences = preferences
    }

    public func requestAccess() async -> Bool {
        // Full access: the mirror reads its own copies back to replace
        // and remove them.
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    private func identifierKey(_ groupId: Uuid) -> String {
        "calendar-mirror.calendar.\(groupId)"
    }

    private func calendar(of groupId: Uuid) -> EKCalendar? {
        preferences.string(forKey: identifierKey(groupId)).flatMap { store.calendar(withIdentifier: $0) }
    }

    /// Where the phone puts new events; a phone without any account has
    /// its local source.
    private var sourceOfNewCalendars: EKSource? {
        store.defaultCalendarForNewEvents?.source ?? store.sources.first(where: { $0.sourceType == .local }) ?? store.sources.first
    }

    public func accountOfNewCalendars() async -> String? {
        guard let source = sourceOfNewCalendars, source.sourceType != .local else { return nil }
        return source.title
    }

    private func makeCalendar(for groupId: Uuid, title: String) throws -> EKCalendar {
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = title
        guard let source = sourceOfNewCalendars else {
            throw EKError(.calendarHasNoSource)
        }
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        preferences.set(calendar.calendarIdentifier, forKey: identifierKey(groupId))
        return calendar
    }

    private static func url(for key: String) -> URL? {
        key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: "deappje://calendar/\($0)") }
    }

    private static func key(of event: EKEvent) -> String? {
        guard let url = event.url, url.scheme == "deappje", url.host == "calendar" else { return nil }
        return String(url.path.dropFirst()).removingPercentEncoding
    }

    /// The copies in a calendar: EventKit answers a span of at most four
    /// years, which holds everything the mirror writes.
    private func copies(in calendar: EKCalendar) -> [(key: String, event: EKEvent)] {
        let now = Date()
        let span = 2 * 365 * 24 * 3600.0
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-span), end: now.addingTimeInterval(span), calendars: [calendar])
        return store.events(matching: predicate).compactMap { event in EventKitCalendar.key(of: event).map { ($0, event) } }
    }

    public func events(of groupId: Uuid) async -> [MirroredEvent] {
        guard let calendar = calendar(of: groupId) else { return [] }
        return copies(in: calendar).map { key, event in
            MirroredEvent(key: key, title: event.title ?? "", allDay: event.isAllDay, start: event.startDate, end: event.endDate, location: event.location ?? "")
        }
    }

    public func write(_ event: MirroredEvent, for groupId: Uuid, calendarTitle title: String) async throws {
        let calendar = try calendar(of: groupId) ?? makeCalendar(for: groupId, title: title)
        if calendar.title != title {
            calendar.title = title
            try store.saveCalendar(calendar, commit: true)
        }
        let copy = copies(in: calendar).first { $0.key == event.key }?.event ?? EKEvent(eventStore: store)
        copy.calendar = calendar
        copy.title = event.title
        copy.isAllDay = event.allDay
        copy.startDate = event.start
        copy.endDate = event.end
        copy.location = event.location.isEmpty ? nil : event.location
        copy.url = EventKitCalendar.url(for: event.key)
        try store.save(copy, span: .thisEvent, commit: true)
    }

    public func remove(key: String, from groupId: Uuid) async throws {
        guard let calendar = calendar(of: groupId) else { return }
        for copy in copies(in: calendar) where copy.key == key {
            try store.remove(copy.event, span: .thisEvent, commit: true)
        }
    }

    public func removeCalendar(of groupId: Uuid) async throws {
        guard let calendar = calendar(of: groupId) else { return }
        try store.removeCalendar(calendar, commit: true)
        preferences.set(nil, forKey: identifierKey(groupId))
    }
}
