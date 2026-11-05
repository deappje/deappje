import DeappjeCore
import Foundation
import Observation

/// One group's venues, as a list. No map: every embedded map fetches
/// tiles from a third party (docs/01-deappje/07-shells.md).
@MainActor
@Observable
public final class PlacesModel: SectionModel {
    /// The venues, by name.
    public var venues: [ObjectView] {
        snapshot.all(.venue).sorted { a, b in
            let order = (a.body.venue?.name ?? "").localizedCaseInsensitiveCompare(b.body.venue?.name ?? "")
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}
