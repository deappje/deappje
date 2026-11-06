import DeappjeCore
import Foundation
import Observation

/// A form that cannot be saved as it stands, and why. Nothing was written.
public struct FormProblem: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// An event as its form holds it. An all-day event's two days are days of
/// the person's calendar; a timed one's are moments.
public struct EventDraft: Equatable, Sendable {
    public var title = ""
    public var starts: Date
    public var ends: Date
    public var allDay = false
    public var location = ""
    /// Whether it comes back every year (a birthday of someone who is not
    /// in the app).
    public var yearly = false

    public init(title: String = "", starts: Date, ends: Date, allDay: Bool = false, location: String = "", yearly: Bool = false) {
        self.title = title
        self.starts = starts
        self.ends = ends
        self.allDay = allDay
        self.location = location
        self.yearly = yearly
    }

    /// Why the form cannot be saved; nil when it can. An end before its
    /// start is refused here, before anything is written.
    public func problem(calendar: Calendar = .current) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "An event needs a title."
        }
        let backwards = allDay ? calendar.startOfDay(for: ends) < calendar.startOfDay(for: starts) : ends < starts
        return backwards ? "An event cannot end before it starts." : nil
    }
}

/// One group's calendar for the month shown, as the core derives it
/// (`calendar()`): its events, a yearly one on each of its years, and its
/// members' birthdays. Which entries there are, their titles, the days of
/// an all-day one and the years a birthday brings are the core's; the
/// person's day a timed entry falls on is the phone's to say, since only
/// the platform knows the zone.
@MainActor
@Observable
public final class CalendarModel: SectionModel {
    /// Events, for the form; the month is the core's calendar.
    public override var kinds: [ObjectKind] {
        [.event]
    }

    /// The calendar the days are the person's days in.
    public var calendar = Calendar.current
    /// A moment in the month shown.
    public private(set) var month = Date()
    /// The month's entries, by start: as the core answered them.
    public private(set) var entries: [CalendarEntry] = []

    /// The events this device holds, by their start, whatever month is
    /// shown.
    public var events: [ObjectView] {
        snapshot.all(.event).sorted { a, b in
            ((a.body.event?.starts ?? 0), a.id) < ((b.body.event?.starts ?? 0), b.id)
        }
    }

    /// The range the core is asked for: the days named, and the instants
    /// those days begin and end at where the person is.
    public struct Range: Equatable, Sendable {
        public let firstDay: String
        public let lastDay: String
        public let fromMs: Int64
        public let toMs: Int64
    }

    /// The range of whole days from the day `first` falls on up to and
    /// including the day `last` falls on.
    public func range(from first: Date, through last: Date) -> Range {
        let from = calendar.startOfDay(for: first)
        let to = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) ?? last
        return Range(
            firstDay: Days.name(of: first, in: calendar), lastDay: Days.name(of: last, in: calendar),
            fromMs: Int64(from.timeIntervalSince1970 * 1000), toMs: Int64(to.timeIntervalSince1970 * 1000)
        )
    }

    /// The month shown, as a range.
    public var shownRange: Range {
        let first = calendar.dateInterval(of: .month, for: month)?.start ?? month
        let last = calendar.date(byAdding: DateComponents(month: 1, day: -1), to: first) ?? first
        return range(from: first, through: last)
    }

    /// Reads the group, then the month's calendar out of the core.
    public override func load() async {
        await super.load()
        let range = shownRange
        entries = (try? await core.calendar(groupId: groupId, firstDay: range.firstDay, lastDay: range.lastDay, fromMs: range.fromMs, toMs: range.toMs)) ?? []
    }

    /// Shows the month a moment is in.
    public func show(month: Date) async {
        self.month = month
        await load()
    }

    /// Shows the month `months` after the one shown (before, when negative).
    public func step(months: Int) async {
        await show(month: calendar.date(byAdding: .month, value: months, to: calendar.dateInterval(of: .month, for: month)?.start ?? month) ?? month)
    }

    /// One day of the month and the entries listed under it.
    public struct Day: Identifiable, Equatable, Sendable {
        /// The day, as the core names days: `YYYY-MM-DD`.
        public let name: String
        public let entries: [CalendarEntry]

        public var id: String { name }
    }

    /// The day an entry is listed under: an all-day entry's first day as
    /// the core names it, a timed entry's start as the person's day; one
    /// that began before the month, the month's first day.
    public func day(of entry: CalendarEntry) -> String {
        let own = entry.allDay ? entry.firstDay : Days.name(of: Date(timeIntervalSince1970: Double(entry.startsMs) / 1000), in: calendar)
        return max(own, shownRange.firstDay)
    }

    /// The month's entries under their days, the days in order; within a
    /// day the all-day entries first, then in the core's order.
    public var days: [Day] {
        var byDay: [String: [CalendarEntry]] = [:]
        for entry in entries {
            byDay[day(of: entry), default: []].append(entry)
        }
        return byDay.keys.sorted().map { name in
            let listed = byDay[name] ?? []
            return Day(name: name, entries: listed.filter(\.allDay) + listed.filter { !$0.allDay })
        }
    }

    /// The event an entry is an occurrence of, to edit; none for a
    /// birthday, which is its member's profile.
    public func event(of entry: CalendarEntry) -> ObjectView? {
        entry.kind == .event ? snapshot[entry.objectId] : nil
    }

    /// What an entry says besides its title: a birthday, and the age it
    /// brings where the profile gives the year; how many years a yearly
    /// event has come round. The number is the core's.
    public func note(for entry: CalendarEntry) -> String? {
        switch entry.kind {
        case .birthday:
            if let years = entry.years, years > 0 { return "Birthday, turns \(years)" }
            return "Birthday"
        case .event:
            guard entry.yearly else { return nil }
            if let years = entry.years, years > 0 { return "Every year, for \(years) \(years == 1 ? "year" : "years") now" }
            return "Every year"
        }
    }

    /// The day an event starts on.
    public func day(of event: Event) -> (year: Int, month: Int, day: Int) {
        let date = Date(timeIntervalSince1970: Double(event.starts) / 1000)
        let parts = (event.allDay ? Days.utc : calendar).dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The form for an event that exists.
    public func draft(of event: Event) -> EventDraft {
        if event.allDay {
            // The last day is the one before the end's midnight.
            let lastDay = max(event.starts, event.ends - 1)
            return EventDraft(title: event.title, starts: localDay(ofUtc: event.starts), ends: localDay(ofUtc: lastDay), allDay: true, location: event.location, yearly: event.yearly)
        }
        return EventDraft(
            title: event.title, starts: Date(timeIntervalSince1970: Double(event.starts) / 1000), ends: Date(timeIntervalSince1970: Double(event.ends) / 1000),
            allDay: false, location: event.location, yearly: event.yearly
        )
    }

    private func localDay(ofUtc ms: Int64) -> Date {
        Days.localDate(ofUtcDay: ms, in: calendar)
    }

    private func utcMidnight(of date: Date, daysLater: Int = 0) -> Int64 {
        Days.utcMidnight(of: date, in: calendar, daysLater: daysLater)
    }

    private func event(from draft: EventDraft, geo: Geo?) throws -> Event {
        if let problem = draft.problem(calendar: calendar) {
            lastError = problem
            throw FormProblem(problem)
        }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let location = draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.allDay {
            return Event(title: title, starts: utcMidnight(of: draft.starts), ends: utcMidnight(of: draft.ends, daysLater: 1), allDay: true, location: location, geo: geo, yearly: draft.yearly)
        }
        return Event(
            title: title, starts: Int64(draft.starts.timeIntervalSince1970 * 1000), ends: Int64(draft.ends.timeIntervalSince1970 * 1000),
            allDay: false, location: location, geo: geo, yearly: draft.yearly
        )
    }

    /// A new event from its form. A form with a problem is refused before
    /// anything is written.
    @discardableResult
    public func create(_ draft: EventDraft) async throws -> Uuid {
        let body = try event(from: draft, geo: nil)
        return try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .event(body)) }
    }

    /// An event changed through its form; where it is on the map stays.
    public func update(_ id: Uuid, _ draft: EventDraft) async throws {
        let body = try event(from: draft, geo: snapshot[id]?.body.event?.geo)
        try await write { try await core.editObject(groupId: groupId, id: id, body: .event(body)) }
    }
}
