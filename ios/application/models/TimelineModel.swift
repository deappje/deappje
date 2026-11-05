import DeappjeCore
import Foundation
import Observation

/// One group's timeline: its posts, newest first, and the writes a person
/// makes to them. Every write is local to the core's outbox until the sync
/// that follows it pushes it.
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

    /// Edit and delete are offered on one's own posts only: the core
    /// refuses another member's edit, and the screen keeps a delete to the
    /// author as well.
    public func canChange(_ post: ObjectView) -> Bool {
        context.canWrite && isMine(post)
    }

    /// A new post, then a sync.
    @discardableResult
    public func post(_ text: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .post(Post(text: text))) }
    }

    /// New text for an own post, then a sync.
    public func edit(_ id: Uuid, text: String) async throws {
        try await write { try await core.editObject(groupId: groupId, id: id, body: .post(Post(text: text))) }
    }
}
