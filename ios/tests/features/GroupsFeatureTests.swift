import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Groups and membership" (docs/01-deappje/03-testing.md).
final class GroupsFeatureTests: XCTestCase {
    private let world = World(seed: 12)
    private let uuid = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

    private func isUuid(_ s: String) -> Bool {
        s.range(of: uuid, options: .regularExpression) != nil
    }

    func testF06Create() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await a.core.createGroup(parentGroupId: nil)
        XCTAssertTrue(isUuid(g), g)
        let profileId = try await a.core.createObject(groupId: g, parentId: nil, body: profile("Us", "the three of us"))
        XCTAssertEqual(profileId, a.core.groupProfileId(groupId: g))
        // Before the sync: the key held, the profile pending.
        var listed = try await group(a, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: true, phase: "new", role: "admin"))
        let pending = await a.core.readObject(groupId: g, id: profileId)
        XCTAssertEqual(pending?.pending, true)
        XCTAssertEqual(pending?.seq, 0)
        XCTAssertEqual(pending?.author, userA)
        XCTAssertEqual(pending?.body, profile("Us", "the three of us"))
        let report = try await a.core.sync()
        XCTAssertTrue(report.changed.contains(g))
        XCTAssertEqual(report.failures, [])
        listed = try await group(a, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: true, phase: "holder", role: "admin"))
        // The creator is an admin, holding key 1.
        let members = try await a.core.listMembers(groupId: g)
        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(members[0].groupId, g)
        XCTAssertEqual(members[0].userId, userA)
        XCTAssertEqual(members[0].role, "admin")
        XCTAssertTrue(isUuid(members[0].id))
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])
        // The key, and the device it came from: this one, which minted it.
        XCTAssertEqual(a.storage.get(key: "k/\(g)/1")?.count, 32 + 16)
        let objects = await a.core.listObjects(groupId: g)
        XCTAssertEqual(objects.count, 1)
        XCTAssertEqual(objects[0].id, profileId)
        XCTAssertEqual(objects[0].seq, 1)
        XCTAssertEqual(objects[0].pending, false)
        XCTAssertEqual(objects[0].body.groupProfile?.name, "Us")
    }

    func testF07JoinByInvite() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Us")
        let p = try await post(a, g, "hello")
        _ = try await a.core.sync()
        let link = try await invite(a, g)
        XCTAssertTrue(link.hasPrefix("\(World.origin)/join/"), link)
        XCTAssertNotNil(link.range(of: "/join/[a-z0-9]+#[a-z0-9]+$", options: .regularExpression), link)

        let joined = try await b.core.join(link: link)
        XCTAssertEqual(joined.groupId, g)
        XCTAssertTrue(isUuid(joined.requestId))
        var listed = try await group(b, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: false, phase: "new", role: "member"))
        let nothing = await b.core.listObjects(groupId: g)
        XCTAssertEqual(nothing, [])

        // A sees B's request, the invite vouching for it, with B's fingerprint.
        let pending = try await a.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(pending.count, 1)
        let deviceOfB = await b.core.deviceId()
        let fingerprintOfB = await b.core.fingerprint()
        XCTAssertEqual(pending[0].requestId, joined.requestId)
        XCTAssertEqual(pending[0].userId, userB)
        XCTAssertEqual(pending[0].platform, "ios")
        XCTAssertEqual(pending[0].inviteVerified, true)
        XCTAssertEqual(pending[0].deviceId, deviceOfB)
        XCTAssertEqual(pending[0].fingerprint, fingerprintOfB)
        XCTAssertGreaterThanOrEqual(pending[0].createdAtMs, 0)
        try await tap(a, pending[0])
        let none = try await a.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(none, [])

        // B syncs: the key, then the rows.
        let report = try await b.core.sync()
        XCTAssertEqual(report.keysReceived, [g])
        XCTAssertTrue(report.changed.contains(g))
        XCTAssertEqual(report.failures, [])
        listed = try await group(b, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: true, phase: "holder", role: "member"))
        let seen = await b.core.readObject(groupId: g, id: p)
        XCTAssertEqual(seen?.author, userA)
        XCTAssertEqual(seen?.pending, false)
        XCTAssertEqual(seen?.body, .post(Post(text: "hello")))
        XCTAssertGreaterThan(seen?.seq ?? 0, 0)
        let members = try await b.core.listMembers(groupId: g)
        XCTAssertEqual(members.map { [$0.userId, $0.role] }, [[userA, "admin"], [userB, "member"]])
    }

    func testF08Roles() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Readers")
        try await addMember(a, b, g, role: "viewer")
        var listed = try await group(b, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: true, phase: "holder", role: "viewer"))
        let members = try await b.core.listMembers(groupId: g)
        XCTAssertEqual(members.map { [$0.userId, $0.role] }, [[userA, "admin"], [userB, "viewer"]])
        // A viewer reads.
        let profileId = b.core.groupProfileId(groupId: g)
        let read = await b.core.readObject(groupId: g, id: profileId)
        XCTAssertEqual(read?.body, profile("Readers"))
        // Its writes are refused with `forbidden` before anything enters the
        // outbox: the core knows the caller's role from listGroups.
        let before = await b.core.listObjects(groupId: g)
        let refusedPost = await failure { try await post(b, g, "a viewer's post") }
        XCTAssertEqual(refusedPost?.kind, "forbidden")
        let refusedEdit = await failure { try await b.core.editObject(groupId: g, id: profileId, body: profile("Readers!")) }
        XCTAssertEqual(refusedEdit?.kind, "forbidden")
        let refusedDelete = await failure { try await b.core.deleteObject(groupId: g, id: profileId) }
        XCTAssertEqual(refusedDelete?.kind, "forbidden")
        let after = await b.core.listObjects(groupId: g)
        XCTAssertEqual(after, before)
        XCTAssertTrue(before.allSatisfy { !$0.pending })
        let idle = try await b.core.sync()
        XCTAssertFalse(idle.changed.contains(g))
        XCTAssertEqual(idle.failures, [])
        _ = try await a.core.sync()
        let postsOfA = await a.core.listObjects(groupId: g).of(.post)
        XCTAssertEqual(postsOfA, [])

        // After setMemberRole and a sync (which tells the device its new
        // role) the same write lands.
        try await a.core.setMemberRole(groupId: g, userId: userB, role: "member")
        let still = await failure { try await post(b, g, "a viewer's post") }
        XCTAssertEqual(still?.kind, "forbidden")
        _ = try await b.core.sync()
        listed = try await group(b, g)
        XCTAssertEqual(listed?.role, "member")
        let p = try await post(b, g, "a viewer's post")
        let written = await b.core.readObject(groupId: g, id: p)
        XCTAssertEqual(written?.pending, true)
        let landed = try await b.core.sync()
        XCTAssertEqual(landed.failures, [])
        XCTAssertTrue(landed.changed.contains(g))
        let accepted = await b.core.readObject(groupId: g, id: p)
        XCTAssertEqual(accepted?.pending, false)
        _ = try await a.core.sync()
        let seen = await a.core.readObject(groupId: g, id: p)
        XCTAssertEqual(seen?.author, userB)
        XCTAssertEqual(seen?.body, .post(Post(text: "a viewer's post")))
    }

    func testF09RemovalAndRotation() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let a2 = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Shrinking")
        try await addMember(a, b, g)
        try await addOwnDevice(a, a2, g)
        let before = try await post(a, g, "before")
        try await syncAll(a, b, a2)
        let seenByB = await b.core.readObject(groupId: g, id: before)
        XCTAssertNotNil(seenByB)

        try await a.core.removeMember(groupId: g, userId: userB)
        try await a.core.rotateKeys(groupId: g)
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        let members = try await a.core.listMembers(groupId: g)
        XCTAssertEqual(members.map(\.userId), [userA])
        let after = try await post(a, g, "after")
        _ = try await a.core.sync()

        // B: the group is gone from its list, nothing new reaches it.
        let gone = try await b.core.sync()
        XCTAssertFalse(gone.changed.contains(g))
        XCTAssertFalse(gone.keysReceived.contains(g))
        let listed = try await group(b, g)
        XCTAssertNil(listed)
        let unread = await b.core.readObject(groupId: g, id: after)
        XCTAssertNil(unread)
        let heldByB = await b.core.listObjects(groupId: g)
        XCTAssertFalse(heldByB.map(\.id).contains(after))
        XCTAssertEqual(b.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])

        // A2 receives the new generation and reads what A wrote under it.
        let rotated = try await a2.core.sync()
        XCTAssertEqual(rotated.keysReceived, [g])
        XCTAssertEqual(rotated.failures, [])
        XCTAssertEqual(a2.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        let read = await a2.core.readObject(groupId: g, id: after)
        XCTAssertEqual(read?.author, userA)
        XCTAssertEqual(read?.body, .post(Post(text: "after")))
        let ofA2 = await a2.core.listObjects(groupId: g)
        let ofA = await a.core.listObjects(groupId: g)
        XCTAssertEqual(ofA2, ofA)
    }

    func testF10Leave() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Leaving")
        try await addMember(a, b, g)
        let bp = try await post(b, g, "B's post")
        try await syncAll(b, a)

        try await b.core.leaveGroup(groupId: g)
        let listed = try await group(b, g)
        XCTAssertNil(listed)
        let held = await b.core.listObjects(groupId: g)
        XCTAssertEqual(held, [])
        XCTAssertEqual(b.storage.keys(prefix: "k/\(g)/"), [])
        let members = try await a.core.listMembers(groupId: g)
        XCTAssertEqual(members.map(\.userId), [userA])
        let report = try await b.core.sync()
        XCTAssertFalse(report.changed.contains(g))
        XCTAssertEqual(report.failures, [])
        // What B wrote stays with the group.
        _ = try await a.core.sync()
        let kept = await a.core.readObject(groupId: g, id: bp)
        XCTAssertEqual(kept?.author, userB)
    }

    func testF11Members() async throws {
        let (userA, userB, userC) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let c = try await world.phone(userC)
        let g = try await newGroup(a, "All of us")
        world.server.advance(ms: 1_000)
        try await addMember(a, b, g)
        world.server.advance(ms: 1_000)
        try await addMember(a, c, g, role: "admin")

        let members = try await a.core.listMembers(groupId: g)
        XCTAssertEqual(members.map { [$0.userId, $0.role] }, [[userA, "admin"], [userB, "member"], [userC, "admin"]])
        for member in members {
            XCTAssertTrue(isUuid(member.id))
            XCTAssertEqual(member.groupId, g)
        }
        // Joined in that order, a second apart; the order is the joining order.
        XCTAssertGreaterThanOrEqual(members[1].joinedAtMs - members[0].joinedAtMs, 1_000)
        XCTAssertGreaterThanOrEqual(members[2].joinedAtMs - members[1].joinedAtMs, 1_000)
        // Stable: the same again, and the same from every device.
        let again = try await a.core.listMembers(groupId: g)
        let fromB = try await b.core.listMembers(groupId: g)
        let fromC = try await c.core.listMembers(groupId: g)
        XCTAssertEqual(again, members)
        XCTAssertEqual(fromB, members)
        XCTAssertEqual(fromC, members)
    }

    func testF12Profile() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Us")
        try await addMember(a, b, g, role: "admin")
        let pid = a.core.groupProfileId(groupId: g)
        XCTAssertEqual(pid, b.core.groupProfileId(groupId: g))

        // Offline, two admins edit different fields; both edits survive.
        try await a.core.editObject(groupId: g, id: pid, body: profile("Us two", ""))
        try await b.core.editObject(groupId: g, id: pid, body: profile("Us", "a description"))
        _ = try await a.core.sync()
        let rebased = try await b.core.sync()
        XCTAssertEqual(rebased.invalid, [])
        XCTAssertEqual(rebased.failures, [])
        _ = try await a.core.sync()
        let merged = profile("Us two", "a description")
        var ofA = await a.core.readObject(groupId: g, id: pid)
        var ofB = await b.core.readObject(groupId: g, id: pid)
        XCTAssertEqual(ofA?.body, merged)
        XCTAssertEqual(ofB?.body, merged)
        XCTAssertEqual(ofB?.pending, false)

        // The same field: the later push wins.
        try await a.core.editObject(groupId: g, id: pid, body: profile("A's name", "a description"))
        try await b.core.editObject(groupId: g, id: pid, body: profile("B's name", "a description"))
        _ = try await a.core.sync()
        _ = try await b.core.sync()
        _ = try await a.core.sync()
        ofA = await a.core.readObject(groupId: g, id: pid)
        ofB = await b.core.readObject(groupId: g, id: pid)
        XCTAssertEqual(ofA?.body, profile("B's name", "a description"))
        XCTAssertEqual(ofB?.body, profile("B's name", "a description"))
    }
}
