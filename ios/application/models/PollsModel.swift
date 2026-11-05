import DeappjeCore
import Foundation
import Observation

/// One group's polls. The tally is the core's derivation and is not shown
/// until it exists.
@MainActor
@Observable
public final class PollsModel: SectionModel {
    /// The polls, newest first.
    public var polls: [ObjectView] {
        snapshot.all(.poll).sorted(by: GroupSnapshot.newestFirst)
    }
}
