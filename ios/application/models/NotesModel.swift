import DeappjeCore
import Foundation
import Observation

/// One group's notes.
@MainActor
@Observable
public final class NotesModel: SectionModel {
    /// The notes, by title.
    public var notes: [ObjectView] {
        snapshot.all(.note).sorted { a, b in
            let order = (a.body.note?.title ?? "").localizedCaseInsensitiveCompare(b.body.note?.title ?? "")
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}
