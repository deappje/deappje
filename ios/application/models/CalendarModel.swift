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

/// One group's events, by date. Member birthdays, and a yearly event on
/// each of its years, are the core's calendar derivation and are not shown
/// until it exists: a yearly event stands on the day it was made for.
@MainActor
@Observable
public final class CalendarModel: SectionModel {
    /// The calendar the days are the person's days in.
    public var calendar = Calendar.current

    /// An all-day event is kept as whole days of UTC (its end the midnight
    /// after its last day), so it is the same day for every member.
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// The events, by their start.
    public var events: [ObjectView] {
        snapshot.all(.event).sorted { a, b in
            ((a.body.event?.starts ?? 0), a.id) < ((b.body.event?.starts ?? 0), b.id)
        }
    }

    /// One day of the calendar and the events that start on it.
    public struct Day: Identifiable, Equatable, Sendable {
        /// The day as year, month and day.
        public let year: Int
        public let month: Int
        public let day: Int
        public let events: [ObjectView]

        public var id: String { "\(year)-\(month)-\(day)" }
    }

    /// The events by the day they start on, the days in order; within a
    /// day the all-day events first, then by start.
    public var days: [Day] {
        var days: [Day] = []
        var place: [String: Int] = [:]
        for event in events {
            guard let body = event.body.event else { continue }
            let (year, month, day) = self.day(of: body)
            let fresh = Day(year: year, month: month, day: day, events: [event])
            if let index = place[fresh.id] {
                days[index] = Day(year: year, month: month, day: day, events: days[index].events + [event])
            } else {
                place[fresh.id] = days.count
                days.append(fresh)
            }
        }
        return days
            .map { day in
                let allDay = day.events.filter { $0.body.event?.allDay == true }
                let timed = day.events.filter { $0.body.event?.allDay != true }
                return Day(year: day.year, month: day.month, day: day.day, events: allDay + timed)
            }
            .sorted { ($0.year, $0.month, $0.day) < ($1.year, $1.month, $1.day) }
    }

    /// The day an event starts on.
    public func day(of event: Event) -> (year: Int, month: Int, day: Int) {
        let date = Date(timeIntervalSince1970: Double(event.starts) / 1000)
        let parts = (event.allDay ? CalendarModel.utc : calendar).dateComponents([.year, .month, .day], from: date)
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

    /// The person's day with the same date as a UTC moment's day.
    private func localDay(ofUtc ms: Int64) -> Date {
        let parts = CalendarModel.utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(ms) / 1000))
        return calendar.date(from: parts) ?? Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// The UTC midnight of the person's day, `daysLater` days on.
    private func utcMidnight(of date: Date, daysLater: Int = 0) -> Int64 {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let midnight = CalendarModel.utc.date(from: parts) ?? date
        let moved = CalendarModel.utc.date(byAdding: .day, value: daysLater, to: midnight) ?? midnight
        return Int64(moved.timeIntervalSince1970 * 1000)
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
