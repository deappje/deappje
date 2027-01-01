import DeappjeCore
import Foundation
import Observation

/// One entry as a phone's calendar holds it. An all-day entry's two dates
/// are the starts of its first and its last day where the person is; a
/// timed entry's are its instants.
public struct MirroredEvent: Equatable, Sendable {
    /// The core's key of the entry: what the copy is found again by.
    public let key: String
    public let title: String
    public let allDay: Bool
    public let start: Date
    public let end: Date
    public let location: String

    public init(key: String, title: String, allDay: Bool, start: Date, end: Date, location: String) {
        self.key = key
        self.title = title
        self.allDay = allDay
        self.start = start
        self.end = end
        self.location = location
    }
}

/// The phone's own calendar, as far as the mirror needs it: one calendar
/// per group, holding copies keyed by the core's entry key. EventKit on a
/// phone (`EventKitCalendar`), memory in a test.
@MainActor
public protocol DeviceCalendar: AnyObject {
    /// Asks the person whether deappje may use the phone's calendar.
    func requestAccess() async -> Bool
    /// The copies the group's calendar holds now.
    func events(of groupId: Uuid) async -> [MirroredEvent]
    /// Writes a copy into the group's calendar, which is made under
    /// `title` when there is none yet; a copy with the same key is replaced.
    func write(_ event: MirroredEvent, for groupId: Uuid, calendarTitle title: String) async throws
    /// Takes a copy out of the group's calendar.
    func remove(key: String, from groupId: Uuid) async throws
    /// Removes the group's calendar with everything in it.
    func removeCalendar(of groupId: Uuid) async throws
    /// The account a new calendar of this phone is kept in and copied to
    /// (iCloud, Google, Exchange, by the name the phone gives it), or nil
    /// when it stays on the phone. The mirror writes the group's events
    /// and birthdays in the clear, so a person is told this before they
    /// switch it on.
    func accountOfNewCalendars() async -> String?
}

extension DeviceCalendar {
    public func accountOfNewCalendars() async -> String? { nil }
}

/// A calendar in memory: a test's phone, and a phone before anyone gave
/// it another.
@MainActor
public final class MemoryDeviceCalendar: DeviceCalendar {
    /// Whether the person says yes when asked.
    public var grants = true
    /// How often the person was asked.
    public private(set) var asked = 0
    /// The calendars by group: their title and their copies by key.
    public private(set) var calendars: [Uuid: (title: String, events: [String: MirroredEvent])] = [:]

    public init() {}

    public func requestAccess() async -> Bool {
        asked += 1
        return grants
    }

    public func events(of groupId: Uuid) async -> [MirroredEvent] {
        (calendars[groupId]?.events.values).map { Array($0).sorted { ($0.start, $0.key) < ($1.start, $1.key) } } ?? []
    }

    public func write(_ event: MirroredEvent, for groupId: Uuid, calendarTitle title: String) async throws {
        var held = calendars[groupId] ?? (title: title, events: [:])
        held.title = title
        held.events[event.key] = event
        calendars[groupId] = held
    }

    public func remove(key: String, from groupId: Uuid) async throws {
        calendars[groupId]?.events[key] = nil
    }

    public func removeCalendar(of groupId: Uuid) async throws {
        calendars[groupId] = nil
    }
}

/// "Mirror into this phone's calendar" (docs/01-deappje/01-architecture.md,
/// "The shells", System calendar): what the core's `calendar()` derives for
/// a group, its events, yearly occurrences and birthdays, copied into a
/// calendar of the phone's own, one per group, each copy keyed by the
/// entry's `key`. A refresh writes what is new or changed and removes what
/// left. Behind a switch per group, and behind the person's yes.
@MainActor
@Observable
public final class CalendarMirror {
    /// The months before this one that are mirrored.
    public static let monthsBack = 1
    /// The months after this one that are mirrored.
    public static let monthsAhead = 12

    private let core: Core
    private let device: DeviceCalendar
    private let preferences: Preferences
    /// Why the last mirroring did not go, for the screen.
    public var lastError: String?

    public init(core: Core, device: DeviceCalendar, preferences: Preferences) {
        self.core = core
        self.device = device
        self.preferences = preferences
    }

    /// Whether the group is mirrored into this phone's calendar.
    public func isOn(_ groupId: Uuid) -> Bool {
        preferences.mirrorsCalendar(groupId)
    }

    /// The account the group's calendar would be kept in and copied to, by
    /// the phone's name for it, or nil when it stays on the phone.
    public func accountOfNewCalendars() async -> String? {
        await device.accountOfNewCalendars()
    }

    /// Turns the mirror on for a group: asks the person, then writes the
    /// group's calendar. Refused, it stays off and nothing is written.
    @discardableResult
    public func turnOn(_ groupId: Uuid, title: String, now: Date = Date(), calendar: Calendar = .current) async -> Bool {
        guard await device.requestAccess() else {
            lastError = "deappje may not use this phone's calendar. You can allow it in Settings."
            return false
        }
        preferences.setMirrorsCalendar(true, for: groupId)
        await refresh(groupId, title: title, now: now, calendar: calendar)
        return true
    }

    /// Turns the mirror off: the group's calendar leaves the phone.
    public func turnOff(_ groupId: Uuid) async {
        preferences.setMirrorsCalendar(false, for: groupId)
        do {
            try await device.removeCalendar(of: groupId)
            lastError = nil
        } catch {
            lastError = "The group's calendar could not be removed from this phone."
        }
    }

    /// The copy of an entry: the core's title, days and instants; a
    /// birthday is said to be one.
    public static func copy(of entry: CalendarEntry, in calendar: Calendar) -> MirroredEvent {
        let title = entry.kind == .birthday ? "Birthday: \(entry.title)" : entry.title
        if entry.allDay, let first = Days.localDate(named: entry.firstDay, in: calendar), let last = Days.localDate(named: entry.lastDay, in: calendar) {
            return MirroredEvent(key: entry.key, title: title, allDay: true, start: first, end: last, location: entry.location)
        }
        return MirroredEvent(
            key: entry.key, title: title, allDay: entry.allDay, start: Date(timeIntervalSince1970: Double(entry.startsMs) / 1000),
            end: Date(timeIntervalSince1970: Double(entry.endsMs) / 1000), location: entry.location
        )
    }

    /// Brings the group's calendar on the phone in line with what the core
    /// derives for last month up to a year ahead: writes what is new or
    /// changed, removes what left. Nothing when the group is not mirrored.
    public func refresh(_ groupId: Uuid, title: String, now: Date = Date(), calendar: Calendar = .current) async {
        guard isOn(groupId) else { return }
        let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let first = calendar.date(byAdding: .month, value: -CalendarMirror.monthsBack, to: thisMonth) ?? thisMonth
        let last = calendar.date(byAdding: DateComponents(month: CalendarMirror.monthsAhead + 1, day: -1), to: thisMonth) ?? thisMonth
        let from = calendar.startOfDay(for: first)
        let to = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) ?? last
        do {
            let entries = try await core.calendar(
                groupId: groupId, firstDay: Days.name(of: first, in: calendar), lastDay: Days.name(of: last, in: calendar),
                fromMs: Int64(from.timeIntervalSince1970 * 1000), toMs: Int64(to.timeIntervalSince1970 * 1000)
            )
            let wanted = entries.map { CalendarMirror.copy(of: $0, in: calendar) }
            let held = Dictionary(await device.events(of: groupId).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            for copy in wanted where held[copy.key] != copy {
                try await device.write(copy, for: groupId, calendarTitle: title)
            }
            let keys = Set(wanted.map(\.key))
            for key in held.keys where !keys.contains(key) {
                try await device.remove(key: key, from: groupId)
            }
            lastError = nil
        } catch {
            lastError = "The group's calendar could not be written to this phone."
        }
    }
}
