import DeappjeCore
import Foundation
import Observation

/// One group's members with their roles, as the server lists them, and
/// each member's profile in the group, as the core holds it.
@MainActor
@Observable
public final class MembersModel: SectionModel {
    /// The members' profiles.
    public override var kinds: [ObjectKind] {
        [.memberProfile]
    }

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

    /// The devices that hold the group's keys, as the server lists them.
    public private(set) var devices: [DeviceView] = []

    /// A member who shares their position in the group now, as the
    /// screen says it until the map shows it: who, how long ago the
    /// position was taken and until when. Never where.
    public struct SharedPosition: Identifiable, Equatable, Sendable {
        public let userId: Uuid
        public let name: String
        /// How old the position is, as the core counts it.
        public let ageMs: Int64
        /// When their sharing ends.
        public let untilMs: Int64

        public var id: Uuid { userId }
    }

    /// The positions the core has to show now (`liveLocations`): none past
    /// its end, read again with every load.
    public private(set) var positions: [LiveLocation] = []
    /// When `positions` were read, on the core's clock: what "until" is
    /// said against.
    public private(set) var positionsReadAtMs: Int64 = 0

    /// The other members who share their position here, by name. One's
    /// own sharing is the notice's.
    public var sharedPositions: [SharedPosition] {
        positions.filter { !$0.mine }.map { SharedPosition(userId: $0.userId, name: name(of: $0.userId), ageMs: $0.ageMs, untilMs: $0.untilMs) }
    }

    /// What the screen says of one: how long ago, and until when.
    public func said(_ position: SharedPosition) -> String {
        "Position taken \(PositionSharing.ageText(position.ageMs)), shared until \(PositionSharing.endText(position.untilMs, now: positionsReadAtMs))."
    }
    /// The members of the parent group who are not in this subgroup yet,
    /// each with the name they have in the parent: who an admin can add.
    public private(set) var candidates: [(userId: Uuid, name: String?)] = []

    /// Reads the profiles out of the core and asks the server who is in,
    /// with which devices, and for a subgroup who of the parent is not.
    /// What the screen says when the members are not what the server just
    /// said; nil when they are.
    public var staleNote: String? {
        membersFresh ? nil : "The server cannot be reached. These are the members as this phone last heard them."
    }

    public override func load() async {
        await super.load()
        positions = await core.liveLocations(groupId: groupId)
        // The positions' ages are the core's at this moment: the end is
        // said against the same moment.
        positionsReadAtMs = (positions.first.map { $0.recordedAtMs + $0.ageMs }) ?? 0
        await loadMembers()
        if let mine = members.first(where: { $0.userId == userId }) {
            context.role = mine.role
        }
        if let listed = try? await core.listDevices(groupId: groupId) {
            devices = listed
        }
        var open: [(Uuid, String?)] = []
        if let parent = context.parentGroupId, let inParent = try? await core.knownMembers(groupId: parent).members {
            let names = GroupSnapshot(objects: (try? await core.listObjectsOf(groupId: parent, objectTypes: [ObjectKind.memberProfile.typeName], parentId: nil)) ?? [])
            let here = Set(members.map(\.userId))
            open = inParent.filter { !here.contains($0.userId) }.map { ($0.userId, names.displayName(of: $0.userId)) }
        }
        candidates = open
    }

    /// Whether the screen offers to remove a device: one's own, other than
    /// the one in hand. The server refuses another member's.
    public func canRemove(_ device: DeviceView) -> Bool {
        device.userId == userId && !device.thisDevice
    }

    /// Removes one of the member's own devices (a phone that is lost):
    /// the server forgets it, and every group it could read gets a new
    /// key, so what is written from here on it cannot read.
    public func removeDevice(_ deviceId: Uuid) async throws {
        try await write {
            let toRotate = try await core.removeDevice(deviceId: deviceId)
            for group in toRotate {
                try await core.rotateKeys(groupId: group)
            }
        }
    }

    /// An admin adds a member of the parent group to this subgroup. Their
    /// devices ask for its keys at their next sync, and a holder approves.
    public func add(_ userId: Uuid, as role: String = "member") async throws {
        try await write { _ = try await core.addMember(groupId: groupId, userId: userId, role: role) }
    }

    /// Whether the screen offers to add members of the parent: to an
    /// admin of a subgroup.
    public var canAdd: Bool {
        context.isAdmin && context.parentGroupId != nil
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
