import DeappjeCore
import Foundation
import Observation

/// One group's albums and the photos in them.
@MainActor
@Observable
public final class PhotosModel: SectionModel {
    /// Albums, photos, and what is said under a photo.
    public override var kinds: [ObjectKind] {
        [.album, .photo, .comment, .reaction]
    }

    /// The albums, newest first.
    public var albums: [ObjectView] {
        snapshot.all(.album).sorted(by: GroupSnapshot.newestFirst)
    }

    /// The album's title.
    public static func title(of album: ObjectView) -> String {
        album.body.album?.title ?? ""
    }

    /// The photo the album names as its cover, while this device holds
    /// it: what the album's tile shows. An album that names none has none.
    public func cover(of album: ObjectView) -> ObjectView? {
        album.body.album?.coverPhotoId.flatMap { snapshot[$0] }.flatMap { $0.kind == .photo ? $0 : nil }
    }

    /// The photos in an album, oldest first.
    public func photos(in album: Uuid) -> [ObjectView] {
        snapshot.photos(of: album)
    }

    /// A new album.
    @discardableResult
    public func createAlbum(title: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .album(Album(title: title, coverPhotoId: nil))) }
    }

    /// A new title; the cover stays.
    public func rename(_ album: Uuid, title: String) async throws {
        guard var body = snapshot[album]?.body.album else { return }
        body.title = title
        try await write { try await core.editObject(groupId: groupId, id: album, body: .album(body)) }
    }

    /// Names a photo of the album as its cover; the title stays.
    public func setCover(of album: Uuid, to photo: Uuid?) async throws {
        guard var body = snapshot[album]?.body.album else { return }
        body.coverPhotoId = photo
        try await write { try await core.editObject(groupId: groupId, id: album, body: .album(body)) }
    }
}
