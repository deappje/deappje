import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Session and device" (docs/01-deappje/03-testing.md): the
/// core through the bindings over the in-memory server, every seam in
/// memory.
final class SessionFeatureTests: XCTestCase {
    private let world = World(seed: 11)

    func testF01SignIn() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let identity = try await a.core.restoreSession()
        XCTAssertEqual(identity?.id, userA)
        XCTAssertEqual(identity?.email, "\(userA)@example")
        let known = await a.core.userId()
        XCTAssertEqual(known, userA)
        // Without a token there is no session: nobody.
        let nobody = world.anonymous()
        let none = try await nobody.core.restoreSession()
        XCTAssertNil(none)
        let unknown = await nobody.core.userId()
        XCTAssertNil(unknown)
    }

    func testF02Register() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let deviceId = await a.core.deviceId()
        let fingerprint = await a.core.fingerprint()
        XCTAssertNotNil(deviceId.range(of: "^[0-9a-f-]{36}$", options: .regularExpression), deviceId)
        XCTAssertNotNil(fingerprint.range(of: "^[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}$", options: .regularExpression), fingerprint)
        // The world registered once; twice more is still one device.
        try await a.core.registerDevice(platform: "ios")
        try await a.core.registerDevice(platform: "ios")
        let deviceIdAfter = await a.core.deviceId()
        let fingerprintAfter = await a.core.fingerprint()
        XCTAssertEqual(deviceIdAfter, deviceId)
        XCTAssertEqual(fingerprintAfter, fingerprint)
        XCTAssertEqual(a.secrets.getSecret(name: "device_id"), deviceId)
        // One device on the server: a second phone of the same user sees one
        // request from it, under that id and fingerprint, when it asks for keys.
        let a2 = try await world.phone(userA)
        let g = try await newGroup(a2, "Mine")
        _ = try await a.core.sync()
        let pending = try await a2.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(pending.map { [$0.deviceId, $0.fingerprint, $0.platform] }, [[deviceId, fingerprint, "ios"]])
    }

    func testF03Reopen() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Kept")
        _ = try await post(a, g, "before the reopen")
        _ = try await a.core.sync()
        let deviceId = await a.core.deviceId()
        let fingerprint = await a.core.fingerprint()
        let before = await a.core.listObjects(groupId: g)
        XCTAssertEqual(before.count, 2)
        let keys = a.storage.keys(prefix: "k/\(g)/")
        XCTAssertEqual(keys, ["k/\(g)/1"])

        // The same storage, secrets and key: the same device, signed in still.
        let again = try await world.phone(userA, kept: a)
        let deviceIdAgain = await again.core.deviceId()
        let fingerprintAgain = await again.core.fingerprint()
        XCTAssertEqual(deviceIdAgain, deviceId)
        XCTAssertEqual(fingerprintAgain, fingerprint)
        XCTAssertEqual(again.storage.keys(prefix: "k/\(g)/"), keys)
        let after = await again.core.listObjects(groupId: g)
        XCTAssertEqual(after, before)
        let listed = try await group(again, g)
        XCTAssertEqual(listed, GroupView(id: g, parentGroupId: nil, holdsKeys: true, phase: "holder", role: "admin"))
        // And it goes on as that device: a sync changes nothing, a post lands.
        let report = try await again.core.sync()
        XCTAssertEqual(report.keysReceived, [])
        XCTAssertEqual(report.startedOver, [])
        XCTAssertEqual(report.failures, [])
        _ = try await post(again, g, "after the reopen")
        _ = try await again.core.sync()
        let grown = await again.core.listObjects(groupId: g)
        XCTAssertEqual(grown.count, 3)
    }

    func testF04Logout() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Gone")
        try await a.core.logout()
        let restored = try await a.core.restoreSession()
        XCTAssertNil(restored)
        let known = await a.core.userId()
        XCTAssertNil(known)
        XCTAssertNil(a.secrets.getSecret(name: "session_token"))
        let refused = await failure { try await post(a, g, "nobody's") }
        XCTAssertEqual(refused, .NotSignedIn)
        XCTAssertEqual(refused?.kind, "not_signed_in")
        let held = await a.core.listObjects(groupId: g)
        XCTAssertEqual(held.count, 1)
        // The server no longer knows the phone either.
        let listing = await failure { try await a.core.listGroups() }
        XCTAssertEqual(listing?.kind, "api")
        XCTAssertEqual(listing?.code, "permission_denied")
    }

    func testF05Outage() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Flaky")
        let p = try await post(a, g, "written offline")
        let before = await a.core.listObjects(groupId: g)
        let written = before.first { $0.id == p }
        XCTAssertEqual(written?.pending, true)
        XCTAssertEqual(written?.seq, 0)

        world.server.setOutage(outage: true)
        let down = await failure { try await a.core.sync() }
        XCTAssertEqual(down?.kind, "api")
        XCTAssertEqual(down?.code, "unavailable")
        // The store is as it was; the outbox keeps the write.
        let during = await a.core.listObjects(groupId: g)
        XCTAssertEqual(during, before)
        let waiting = await a.core.readObject(groupId: g, id: p)
        XCTAssertEqual(waiting?.pending, true)

        world.server.setOutage(outage: false)
        let report = try await a.core.sync()
        XCTAssertEqual(report.changed, [g])
        XCTAssertEqual(report.failures, [])
        let landed = await a.core.readObject(groupId: g, id: p)
        XCTAssertEqual(landed?.pending, false)
        XCTAssertEqual(landed?.body, .post(Post(text: "written offline")))
        XCTAssertGreaterThan(landed?.seq ?? 0, 0)
    }
}
