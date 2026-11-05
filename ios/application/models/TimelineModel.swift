import DeappjeCore
import Foundation
import Observation

/// One group's timeline: its posts, newest first, each with its photos,
/// comments and reactions, and the writes a person makes to them. Every
/// write is local to the core's outbox until the sync that follows it
/// pushes it. The rest of the group's activity is the core's timeline
/// projection and is not shown until it exists.
@MainActor
@Observable
public final class TimelineModel: SectionModel {
    /// The posts this device can read, newest first.
    public var posts: [ObjectView] {
        snapshot.all(.post).sorted(by: GroupSnapshot.newestFirst)
    }

    /// The post's text.
    public static func text(of post: ObjectView) -> String {
        post.body.post?.text ?? ""
    }

    /// A new post with its photos, then a sync. A photo that cannot be
    /// uploaded takes the whole post back.
    @discardableResult
    public func post(_ text: String, photos: [PreparedImage] = []) async throws -> Uuid {
        try await write {
            let id = try await core.createObject(groupId: groupId, parentId: nil, body: .post(Post(text: text)))
            do {
                for image in photos {
                    _ = try await attach(image, to: id)
                }
            } catch {
                try? await core.deleteObject(groupId: groupId, id: id)
                throw error
            }
            return id
        }
    }

    /// New text for an own post, then a sync.
    public func edit(_ id: Uuid, text: String) async throws {
        try await write { try await core.editObject(groupId: groupId, id: id, body: .post(Post(text: text))) }
    }
}
