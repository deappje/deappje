import DeappjeCore
import Foundation
import Observation

/// One group's todo lists and their items.
@MainActor
@Observable
public final class ListsModel: SectionModel {
    /// The todo lists, oldest first.
    public var lists: [ObjectView] {
        snapshot.all(.todoList).sorted(by: GroupSnapshot.oldestFirst)
    }
}
