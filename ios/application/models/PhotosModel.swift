import DeappjeCore
import Foundation
import Observation

/// One group's albums and the photos in them.
@MainActor
@Observable
public final class PhotosModel: SectionModel {
    /// The albums, newest first.
    public var albums: [ObjectView] {
        snapshot.all(.album).sorted(by: GroupSnapshot.newestFirst)
    }
}
