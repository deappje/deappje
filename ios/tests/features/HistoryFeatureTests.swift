import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "A second device, history and the window"
/// (docs/01-deappje/03-testing.md). `advance` moves the relay's clock,
/// `sweep` runs its eviction and request expiry (core/AGENTS.md).
final class HistoryFeatureTests: XCTestCase {
    private let world = World(seed: 13)

    private func phase(_ phone: Phone, _ g: Uuid) async throws -> String? {
        try await group(phone, g)?.phase
    }

    private func texts(_ phone: Phone, _ g: Uuid) async -> [String] {
        await phone.core.listObjects(groupId: g).compactMap { $0.body.post?.text }
    }

    private func withoutSecrets(_ objects: [ObjectView]) -> [ObjectView] {
        objects.filter { $0.kind != .inviteSecret }
    }

    func testF13OwnDevice() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Mine")
        _ = try await post(a, g, "one")
        _ = try await post(a, g, "two")
        _ = try await a.core.sync()

        // A2 signs in as A's user, registers, syncs: it asks for the keys.
        let a2 = try await world.phone(userA)
        let asked = try await a2.core.sync()
        XCTAssertEqual(asked.keysReceived, [])
        XCTAssertEqual(asked.failures, [])
        let listed = try await group(a2, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: false, phase: "new", role: "admin"))
        let nothing = await a2.core.listObjects(groupId: g)
        XCTAssertEqual(nothing, [])

        let pending = try await a.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(pending.count, 1)
        let deviceOfA2 = await a2.core.deviceId()
        let fingerprintOfA2 = await a2.core.fingerprint()
        XCTAssertEqual(pending[0].userId, userA)
        XCTAssertEqual(pending[0].platform, "ios")
        XCTAssertEqual(pending[0].deviceId, deviceOfA2)
        XCTAssertEqual(pending[0].fingerprint, fingerprintOfA2)
        // No invite vouches for a device of one's own: the field is absent,
        // and there is nothing a tap could seal its keys under. Its pairing
        // code carries what is.
        XCTAssertNil(pending[0].inviteVerified)
        XCTAssertTrue(pending[0].needsPairing)
        let codeOfA2 = await a2.core.pairingCode()
        let paired = try await a.core.approvePairing(scanned: codeOfA2)
        XCTAssertEqual(paired.count, 1)

        let report = try await a2.core.sync()
        XCTAssertEqual(report.keysReceived, [g])
        XCTAssertTrue(report.changed.contains(g))
        let phaseOfA2 = try await phase(a2, g)
        XCTAssertEqual(phaseOfA2, "holder")
        let ofA2 = await a2.core.listObjects(groupId: g)
        let ofA = await a.core.listObjects(groupId: g)
        XCTAssertEqual(ofA2, ofA)
        let textsOfA2 = await texts(a2, g)
        let textsOfA = await texts(a, g)
        XCTAssertEqual(textsOfA2, textsOfA)
        XCTAssertEqual(textsOfA.sorted(), ["one", "two"])
    }

    func testF14CatchUpAfterEviction() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let a2 = try await world.phone(userA)
        let g = try await newGroup(a, "Old timers")
        try await addOwnDevice(a, a2, g)
        var posts: [Uuid] = []
        for text in ["first", "second", "third"] {
            posts.append(try await post(a, g, text))
        }
        try await syncAll(a, a2)
        let held = await a.core.listObjects(groupId: g)
        XCTAssertEqual(held.count, 4)

        // Every device acked, the window passes and the sweep empties the server.
        world.windowPasses()

        // B joins: the key comes, and the window holds only the invite secret
        // A pushed after the sweep; the rest is a holder's to give.
        let b = try await world.phone(userB)
        try await addMember(a, b, g)
        var phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "catching_up")
        let early = await b.core.listObjects(groupId: g)
        XCTAssertEqual(early.map(\.kind), [.inviteSecret])
        let waiting = try await b.core.sync()
        XCTAssertEqual(waiting.failures, [])
        phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "catching_up")

        // A syncs: it serves the history; B's next sync makes it a holder.
        let served = try await a.core.sync()
        XCTAssertEqual(served.failures, [])
        let done = try await b.core.sync()
        XCTAssertTrue(done.changed.contains(g))
        XCTAssertEqual(done.startedOver, [])
        XCTAssertEqual(done.failures, [])
        phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "holder")
        let seen = await b.core.listObjects(groupId: g)
        for p in posts {
            let row = seen.first { $0.id == p }
            XCTAssertEqual(row?.author, userA)
            XCTAssertEqual(row?.pending, false)
        }
        XCTAssertEqual(withoutSecrets(seen), held)
    }

    func testF15NoWakeUp() async throws {
        // No `historyReady` call at all: the catch-up completes on the next
        // sync all the same, which is what a dropped push costs.
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Quiet")
        var posts: [Uuid] = []
        for text in ["first", "second"] {
            posts.append(try await post(a, g, text))
        }
        _ = try await a.core.sync()
        world.windowPasses()

        let b = try await world.phone(userB)
        try await addMember(a, b, g)
        var phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "catching_up")
        _ = try await a.core.sync()
        // B's next sync reads its request itself and finishes.
        let done = try await b.core.sync()
        XCTAssertTrue(done.changed.contains(g))
        phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "holder")
        for p in posts {
            let row = await b.core.readObject(groupId: g, id: p)
            XCTAssertEqual(row?.author, userA)
            XCTAssertEqual(row?.pending, false)
        }
        let ofB = await b.core.listObjects(groupId: g)
        let ofA = await a.core.listObjects(groupId: g)
        XCTAssertEqual(withoutSecrets(ofB), withoutSecrets(ofA))
    }

    func testF16JoinersTogether() async throws {
        let (userA, userB, userC) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Crowd")
        var posts: [Uuid] = []
        for text in ["first", "second", "third"] {
            posts.append(try await post(a, g, text))
        }
        _ = try await a.core.sync()
        world.windowPasses()

        // Two links, then B and C join within the grace of each other: both
        // get the key and both wait on a holder (A does not sync in between,
        // or its first restore would already be in the window for the second).
        let b = try await world.phone(userB)
        let c = try await world.phone(userC)
        let first = try await a.core.createInvite(groupId: g, role: "member", expiresAtMs: 0, maxUses: 0)
        let second = try await a.core.createInvite(groupId: g, role: "member", expiresAtMs: 0, maxUses: 0)
        _ = try await a.core.sync()
        _ = try await b.core.join(link: World.origin + first)
        _ = try await c.core.join(link: World.origin + second)
        try await approve(a, b)
        try await approve(a, c)
        let keysOfB = try await b.core.sync()
        let keysOfC = try await c.core.sync()
        XCTAssertEqual(keysOfB.keysReceived, [g])
        XCTAssertEqual(keysOfC.keysReceived, [g])
        let phaseOfB = try await phase(b, g)
        let phaseOfC = try await phase(c, g)
        XCTAssertEqual(phaseOfB, "catching_up")
        XCTAssertEqual(phaseOfC, "catching_up")

        // One sync of A serves both: the second request is covered by the
        // first, so one upload is one request served.
        let served = try await a.core.sync()
        XCTAssertEqual(served.failures, [])
        XCTAssertEqual(served.historyServed, 1)
        for joiner in [b, c] {
            let done = try await joiner.core.sync()
            XCTAssertTrue(done.changed.contains(g))
            XCTAssertEqual(done.historyServed, 0)
            let phaseOfJoiner = try await phase(joiner, g)
            XCTAssertEqual(phaseOfJoiner, "holder")
            for p in posts {
                let row = await joiner.core.readObject(groupId: g, id: p)
                XCTAssertEqual(row?.author, userA)
                XCTAssertEqual(row?.pending, false)
            }
        }
        let ofB = await b.core.listObjects(groupId: g)
        let ofC = await c.core.listObjects(groupId: g)
        XCTAssertEqual(ofB, ofC)
    }

    func testF17StartOver() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Away")
        try await addMember(a, b, g)
        let p1 = try await post(b, g, "old")
        try await syncAll(b, a)

        // B edits its post offline and stays away; A writes on, a window
        // passes, A writes again, and the sweep drops B's row with the old rows.
        try await b.core.editObject(groupId: g, id: p1, body: .post(Post(text: "old, edited away")))
        let p2 = try await post(a, g, "meanwhile")
        _ = try await a.core.sync()
        world.server.advance(ms: windowMs + hourMs)
        let p3 = try await post(a, g, "fresh")
        _ = try await a.core.sync()
        world.server.sweep()

        let report = try await b.core.sync()
        XCTAssertEqual(report.startedOver, [g])
        XCTAssertEqual(report.failures, [])
        var phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "catching_up")
        // The window holds only the fresh row; the edit waits in the outbox.
        let early = await b.core.listObjects(groupId: g)
        XCTAssertEqual(early.map(\.id), [p3])

        // A serves the history; B catches up and its edit lands, rebased onto
        // the row as it is now.
        _ = try await a.core.sync()
        let done = try await b.core.sync()
        XCTAssertTrue(done.changed.contains(g))
        XCTAssertEqual(done.startedOver, [])
        phaseOfB = try await phase(b, g)
        XCTAssertEqual(phaseOfB, "holder")
        let edited = await b.core.readObject(groupId: g, id: p1)
        XCTAssertEqual(edited?.pending, false)
        XCTAssertEqual(edited?.body, .post(Post(text: "old, edited away")))
        let meanwhile = await b.core.readObject(groupId: g, id: p2)
        XCTAssertEqual(meanwhile?.body, .post(Post(text: "meanwhile")))
        _ = try await a.core.sync()
        let seenByA = await a.core.readObject(groupId: g, id: p1)
        XCTAssertEqual(seenByA?.body, .post(Post(text: "old, edited away")))
        let ofA = await a.core.listObjects(groupId: g)
        let ofB = await b.core.listObjects(groupId: g)
        XCTAssertEqual(ofA, ofB)
    }
}
