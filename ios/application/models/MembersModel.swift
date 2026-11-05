import DeappjeCore
import Foundation
import Observation

/// One group's members with their roles, as the server lists them, and
/// each member's profile in the group, as the core holds it.
@MainActor
@Observable
public final class MembersModel: SectionModel {
    /// The roles a member can have.
    public static let roles = ["admin", "member", "viewer"]

    /// A role's name on the screen.
    public static func title(of role: String) -> String {
        switch role {
        case "admin": "Admin"
        case "member": "Member"
        case "viewer": "Viewer"
        default: role
        }
    }

    /// A member as the list shows them.
    public struct Row: Identifiable, Equatable, Sendable {
        public let userId: Uuid
        public let role: String
        public let joinedAtMs: Int64
        /// The name they gave themselves in this group, if they did.
        public let displayName: String?
        /// Their picture in this group, if they set one.
        public let avatar: Data?
        /// Whether this is the signed-in member.
        public let isMe: Bool

        public var id: Uuid { userId }
    }

    /// The members in the server's order, which is the order they joined in.
    public var rows: [Row] {
        members.map { member in
            let profile = profile(of: member.userId)
            return Row(
                userId: member.userId, role: member.role, joinedAtMs: member.joinedAtMs, displayName: profile?.displayName,
                avatar: profile.flatMap { $0.avatar.isEmpty ? nil : $0.avatar }, isMe: member.userId == userId
            )
        }
    }

    /// Reads the profiles out of the core and asks the server who is in.
    public override func load() async {
        await super.load()
        await loadMembers()
        if let mine = members.first(where: { $0.userId == userId }) {
            context.role = mine.role
        }
    }

    /// A member's profile in this group, if they made one.
    public func profile(of userId: Uuid) -> MemberProfile? {
        snapshot[core.memberProfileId(groupId: groupId, userId: userId)]?.body.memberProfile
    }

    /// A member edits only their own profile; the core refuses another's.
    public func canEditProfile(of userId: Uuid) -> Bool {
        context.canWrite && userId == self.userId
    }

    /// Whether the screen offers a role change and a removal on a member:
    /// to an admin, on everyone but themselves.
    public func canManage(_ row: Row) -> Bool {
        context.isAdmin && !row.isMe
    }

    /// The signed-in member's own profile in this group: their name, their
    /// birthday if they give one, their picture (at most 64 KiB).
    public func saveProfile(displayName: String, birthday: Birthday?, avatar: Data?) async throws {
        let profile = MemberProfile(displayName: displayName, avatar: avatar ?? Data(), birthday: birthday)
        // The profile is the member's one object of its kind: made again,
        // the core edits the one that exists.
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .memberProfile(profile)) }
    }

    /// An admin changes a member's role.
    public func setRole(of userId: Uuid, to role: String) async throws {
        try await write { try await core.setMemberRole(groupId: groupId, userId: userId, role: role) }
    }

    /// An admin removes a member, and the keys are rotated at once: what
    /// is written from here on, the removed member's devices cannot read.
    public func remove(_ userId: Uuid) async throws {
        try await write {
            try await core.removeMember(groupId: groupId, userId: userId)
            try await core.rotateKeys(groupId: groupId)
        }
    }
}
