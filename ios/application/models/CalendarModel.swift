import DeappjeCore
import Foundation
import Observation

/// One group's events. Member birthdays are the core's calendar
/// derivation and are not shown until it exists.
@MainActor
@Observable
public final class CalendarModel: SectionModel {
    /// The events, by their start.
    public var events: [ObjectView] {
        snapshot.all(.event).sorted { a, b in
            ((a.body.event?.starts ?? 0), a.id) < ((b.body.event?.starts ?? 0), b.id)
        }
    }
}
