import CoreImage
import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// What a QR code says, read back by CoreImage's detector: the way a test
/// knows the code on the screen is the text it was made from.
func decodeQR(_ image: CGImage?) -> String? {
    guard let image else { return nil }
    let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
    let features = detector?.features(in: CIImage(cgImage: image)) ?? []
    return features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
}

/// Feature suite, "Screens", the people of a group and this device
/// (docs/01-deappje/03-testing.md, F85 to F87): each scenario against the
/// model its screen draws from, over cores on the in-memory server.
@MainActor
final class PeopleFeatureTests: XCTestCase {
    private let world = World(seed: 20)

    func testF85Members() async throws {
        let (userA, userB, userC) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let c = try await world.phone(userC)
        let g = try await newGroup(a, "All of us")
        world.server.advance(ms: 1_000)
        try await addMember(a, b, g)
        world.server.advance(ms: 1_000)
        try await addMember(a, c, g)
        let modelA = await appModel(a)
        let modelB = await appModel(b)
        let membersA = MembersModel(context: modelA.context(for: g))
        let membersB = MembersModel(context: modelB.context(for: g))

        // The members with roles, in the order they joined; who is "you".
        await membersA.load()
        XCTAssertEqual(membersA.rows.map(\.userId), [userA, userB, userC])
        XCTAssertEqual(membersA.rows.map(\.role), ["admin", "member", "member"])
        XCTAssertEqual(membersA.rows.map(\.isMe), [true, false, false])
        XCTAssertEqual(membersA.rows.map(\.displayName), [nil, nil, nil])
        XCTAssertEqual(MembersModel.title(of: "admin"), "Admin")
        // An admin is offered the role change and the removal, on everyone
        // but themselves; a member on nobody.
        XCTAssertEqual(membersA.rows.map(membersA.canManage), [false, true, true])
        await membersB.load()
        XCTAssertEqual(membersB.rows.map(membersB.canManage), [false, false, false])
        XCTAssertFalse(membersB.context.isAdmin)

        // A member edits only their own profile, and the others see it.
        XCTAssertEqual(membersB.rows.map { membersB.canEditProfile(of: $0.userId) }, [false, true, false])
        try await membersB.saveProfile(displayName: "Bob", birthday: Birthday(month: 5, day: 17, year: nil), avatar: Data([1, 2, 3]))
        XCTAssertEqual(membersB.profile(of: userB), MemberProfile(displayName: "Bob", avatar: Data([1, 2, 3]), birthday: Birthday(month: 5, day: 17, year: nil)))
        await membersA.settle()
        XCTAssertEqual(membersA.rows.map(\.displayName), [nil, "Bob", nil])
        XCTAssertEqual(membersA.rows[1].avatar, Data([1, 2, 3]))
        XCTAssertFalse(membersA.canEditProfile(of: userB))
        XCTAssertTrue(membersA.canEditProfile(of: userA))
        // Saved again it is the same profile, changed.
        try await membersB.saveProfile(displayName: "Bob B.", birthday: Birthday(month: 5, day: 17, year: 1990), avatar: nil)
        XCTAssertEqual(membersB.snapshot.all(.memberProfile).count, 1)
        await membersA.settle()
        XCTAssertEqual(membersA.rows[1].displayName, "Bob B.")
        XCTAssertNil(membersA.rows[1].avatar)
        XCTAssertEqual(membersA.name(of: userB), "Bob B.")

        // An admin changes a role; the member's device learns it at its sync.
        try await membersA.setRole(of: userB, to: "viewer")
        XCTAssertEqual(membersA.rows.map(\.role), ["admin", "viewer", "member"])
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.context.role, "viewer")
        XCTAssertFalse(membersB.context.canWrite)
        XCTAssertFalse(membersB.canEditProfile(of: userB), "a viewer writes nothing, their own profile included")
        try await membersA.setRole(of: userB, to: "member")
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.rows.map(\.role), ["admin", "member", "member"])
        XCTAssertTrue(membersB.context.canWrite)
        // A member who tries is refused by the server, and the screen says so.
        do {
            try await membersB.setRole(of: userC, to: "admin")
            XCTFail("a member changed a role")
        } catch {
            XCTAssertEqual((error as? CoreError)?.code, "permission_denied")
        }
        XCTAssertNotNil(membersB.lastError)
        XCTAssertEqual(membersB.rows.map(\.role), ["admin", "member", "member"])

        // An admin removes a member, after which the keys are rotated: what
        // is written from here on the removed member's phone never reads.
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])
        try await membersA.remove(userC)
        XCTAssertEqual(membersA.rows.map(\.userId), [userA, userB])
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        let after = try await post(a, g, "after C left")
        _ = try await a.core.sync()
        let gone = try await c.core.sync()
        XCTAssertFalse(gone.keysReceived.contains(g))
        let unread = await c.core.readObject(groupId: g, id: after)
        XCTAssertNil(unread)
        XCTAssertEqual(c.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])
        // B, still in, gets the new key and reads on.
        await modelB.sync()
        XCTAssertEqual(b.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        let read = await b.core.readObject(groupId: g, id: after)
        XCTAssertEqual(read?.body, .post(Post(text: "after C left")))
        await membersB.load()
        XCTAssertEqual(membersB.rows.map(\.userId), [userA, userB])

        // Leaving removes the group from the list, and the member from the group.
        XCTAssertEqual(modelB.groupRows.map(\.id), [g])
        let left = await modelB.leaveGroup(g)
        XCTAssertTrue(left)
        XCTAssertEqual(modelB.groupRows, [])
        XCTAssertEqual(b.storage.keys(prefix: "k/\(g)/"), [])
        await membersA.load()
        XCTAssertEqual(membersA.rows.map(\.userId), [userA])
    }

    func testF86Invite() async throws {
        let (userA, userB, userC) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let c = try await world.phone(userC)
        let g = try await newGroup(a, "Open house")
        let modelA = await appModel(a)

        // The invite's role, expiry and uses, then the link and its QR.
        let invite = InviteModel(context: modelA.context(for: g), origin: World.origin)
        XCTAssertTrue(invite.canInvite)
        XCTAssertNil(invite.link)
        XCTAssertNil(invite.qr)
        invite.role = "viewer"
        invite.expiry = .day
        invite.maxUses = 1
        let link = try await invite.create(now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(invite.link, link)
        XCTAssertTrue(link.hasPrefix("\(World.origin)/join/"), link)
        XCTAssertNotNil(link.range(of: "/join/[a-z0-9]+#[a-z0-9]+$", options: .regularExpression), link)
        // The QR decodes to the link, the secret in its fragment included.
        let qr = try XCTUnwrap(invite.qr)
        XCTAssertEqual(qr.width, qr.height)
        XCTAssertGreaterThanOrEqual(qr.width, 200, "large enough for another phone's camera")
        XCTAssertEqual(decodeQR(qr), link)

        // The link works as the form said: B is in as a viewer, and the
        // invite vouches for B's device on A's approvals.
        let modelB = await appModel(b)
        let joined = await modelB.join(link: link)
        XCTAssertEqual(joined?.groupId, g)
        XCTAssertEqual(modelB.groupRows.map(\.role), ["viewer"])
        await modelA.refreshPending()
        XCTAssertEqual(modelA.pending.map(\.advice), [.invite])
        // One use: the next person is refused, and told why.
        let modelC = await appModel(c)
        let refused = await modelC.join(link: link)
        XCTAssertNil(refused)
        XCTAssertEqual(modelC.lastError, "The invite is used up.")
        XCTAssertEqual(modelC.groupRows, [])

        // An invite that holds for a day is refused after it.
        invite.role = "member"
        invite.maxUses = 0
        let second = try await invite.create(now: Date(timeIntervalSince1970: 0))
        XCTAssertNotEqual(second, link)
        XCTAssertEqual(decodeQR(invite.qr), second)
        world.server.advance(ms: 2 * dayMs)
        let late = await modelC.join(link: second)
        XCTAssertNil(late)
        XCTAssertEqual(modelC.lastError, "The invite expired.")
        // One that never expires still works then, as often as anyone likes.
        invite.expiry = .never
        let open = try await invite.create()
        let inC = await modelC.join(link: open)
        XCTAssertEqual(inC?.groupId, g)
        XCTAssertEqual(modelC.groupRows.map(\.role), ["member"])

        // A member who is no admin is not offered the invite, and the
        // server would refuse it.
        try await approve(a, c)
        await modelC.sync()
        let notAdmin = InviteModel(context: modelC.context(for: g), origin: World.origin)
        XCTAssertFalse(notAdmin.canInvite)
        do {
            _ = try await notAdmin.create()
            XCTFail("a member made an invite")
        } catch {
            XCTAssertEqual((error as? CoreError)?.code, "permission_denied")
        }
        XCTAssertNotNil(notAdmin.lastError)
        XCTAssertNil(notAdmin.link)
    }

    func testF87Settings() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Us")
        try await addMember(a, b, g)
        let preferences = Preferences()
        let modelA = AppModel(core: a.core, browser: NoBrowser(), preferences: preferences)
        await modelA.start()
        modelA.deactivated()
        let modelB = await appModel(b)
        let settingsA = GroupSettingsModel(context: modelA.context(for: g))
        let settingsB = GroupSettingsModel(context: modelB.context(for: g))

        // The group's settings as they stand.
        await settingsA.load()
        XCTAssertEqual(settingsA.profile, GroupProfile(name: "Us", description: "", avatar: Data(), messageRetentionMonths: nil, kind: .group))
        XCTAssertEqual(GroupSettingsModel.title(ofRetention: settingsA.profile?.messageRetentionMonths), "12 months, as a group starts")

        // Editing the group's name and retention shows after a sync on the
        // other device, in its settings and in its groups list.
        try await settingsA.save(name: "Us, the three", description: "Since 2019", kind: .group, retentionMonths: 3, avatar: Data([7, 7]))
        XCTAssertEqual(modelA.groupRows.map(\.name), ["Us, the three"])
        await modelB.sync()
        await settingsB.load()
        XCTAssertEqual(settingsB.profile, GroupProfile(name: "Us, the three", description: "Since 2019", avatar: Data([7, 7]), messageRetentionMonths: 3, kind: .group))
        XCTAssertEqual(modelB.groupRows.map(\.name), ["Us, the three"])
        XCTAssertEqual(GroupSettingsModel.title(ofRetention: 3), "3 months")
        XCTAssertEqual(GroupSettingsModel.title(ofRetention: 0), "For good")
        // Two members change different settings at once: both hold.
        try await a.core.editObject(groupId: g, id: a.core.groupProfileId(groupId: g), body: .groupProfile(GroupProfile(name: "Us, the three", description: "Since 2019", avatar: Data([7, 7]), messageRetentionMonths: 0, kind: .group)))
        try await settingsB.save(name: "Us three", description: "Since 2019", kind: .group, retentionMonths: 3, avatar: Data([7, 7]))
        await settingsA.settle()
        await settingsB.settle()
        XCTAssertEqual(settingsA.profile?.name, "Us three")
        XCTAssertEqual(settingsA.profile?.messageRetentionMonths, 0)
        XCTAssertEqual(settingsB.profile, settingsA.profile)
        // A name the core refuses is said, and nothing changes.
        do {
            try await settingsA.save(name: " ", description: "", kind: .group, retentionMonths: nil, avatar: nil)
            XCTFail("a group without a name was saved")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "invalid")
        }
        XCTAssertEqual(settingsA.lastError, "The group needs a name.")
        XCTAssertEqual(settingsA.profile?.name, "Us three")

        // The upload quality for this group is this device's own business:
        // it is kept here and travels nowhere.
        XCTAssertNil(settingsA.uploadQuality)
        XCTAssertEqual(settingsA.context.uploadQuality, .standard)
        settingsA.uploadQuality = .high
        XCTAssertEqual(preferences.groupUploadQuality(g), .high)
        XCTAssertEqual(settingsA.context.uploadQuality, .high)
        XCTAssertNil(settingsB.uploadQuality)
        preferences.uploadQuality = .original
        XCTAssertEqual(settingsA.context.uploadQuality, .high, "the group's own choice goes before the device's")
        settingsA.uploadQuality = nil
        XCTAssertEqual(settingsA.context.uploadQuality, .original)

        // The device page shows the fingerprint and a QR of it.
        let fingerprint = await a.core.fingerprint()
        let deviceId = await a.core.deviceId()
        XCTAssertEqual(modelA.fingerprint, fingerprint)
        XCTAssertNotNil(fingerprint.range(of: "^[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}$", options: .regularExpression))
        XCTAssertEqual(modelA.deviceId, deviceId)
        // The QR is what the core says pairs this device: its id and the
        // hash of its key, for a holder's camera.
        let pairing = await a.core.pairingCode()
        XCTAssertEqual(modelA.pairingCode, pairing)
        XCTAssertNotNil(pairing.range(of: "^deappje://pair/\(deviceId)/[0-9a-f]{64}$", options: .regularExpression), pairing)
        XCTAssertEqual(decodeQR(QRCode.image(for: modelA.pairingCode, scale: 6)), pairing)
        XCTAssertEqual(modelA.preferences.uploadQuality, .original)

        // Sign out returns to sign-in, and the session is gone.
        XCTAssertEqual(modelA.screen, .groups)
        await modelA.signOut()
        XCTAssertEqual(modelA.screen, .signIn)
        XCTAssertEqual(modelA.groupRows, [])
        let restored = try await a.core.restoreSession()
        XCTAssertNil(restored)
    }

    func testF77PairingByScan() async throws {
        let (userA, _, _) = world.users()
        let network = PhoneNetwork(to: world.server)
        let a = try await world.phone(userA, via: network)
        let g1 = try await newGroup(a, "One")
        let g2 = try await newGroup(a, "Two")
        let modelA = await appModel(a)

        // A second device of A's signs in and registers. Its device page
        // shows the QR of what the core says pairs it.
        let a2 = try await world.phone(userA)
        let modelA2 = AppModel(core: a2.core, browser: NoBrowser())
        await modelA2.start(activate: false)
        let code = await a2.core.pairingCode()
        let scanned = try XCTUnwrap(decodeQR(QRCode.image(for: modelA2.pairingCode, scale: 6)))
        XCTAssertEqual(scanned, code)

        // Scanned before the new device has synced, it has asked for
        // nothing yet: said in words, nothing approved.
        var approved = await modelA.pair(scanned: scanned)
        XCTAssertFalse(approved)
        XCTAssertEqual(modelA.pairingResult, "That device has asked for nothing this phone can give. Open deappje on it, let it sync once, and scan again.")

        // After its first sync one scan approves its requests in both
        // groups, and the approvals list is empty without a code compared
        // by eye.
        await modelA2.sync()
        XCTAssertEqual(Set(modelA2.groupRows.map(\.waiting)), [true])
        await modelA.refreshPending()
        XCTAssertEqual(modelA.pending.count, 2)
        approved = await modelA.pair(scanned: scanned)
        XCTAssertTrue(approved)
        XCTAssertEqual(modelA.pairingResult, "Approved. That device can now read 2 groups.")
        XCTAssertEqual(modelA.pending, [])
        let received = try await a2.core.sync()
        XCTAssertEqual(Set(received.keysReceived), [g1, g2])
        await modelA2.sync()
        XCTAssertEqual(Set(modelA2.groupRows.map(\.waiting)), [false])
        XCTAssertEqual(Set(modelA2.groupRows.compactMap(\.name)), ["One", "Two"])

        // A second scan finds nothing left to approve; text that is no
        // code is said to be none.
        approved = await modelA.pair(scanned: scanned)
        XCTAssertFalse(approved)
        XCTAssertTrue(modelA.pairingResult?.hasPrefix("That device has asked for nothing") ?? false)
        approved = await modelA.pair(scanned: "https://example.com/join/abc#def")
        XCTAssertFalse(approved)
        XCTAssertEqual(modelA.pairingResult, "That is not a deappje device code.")

        // A pasted code works the same, spaces around it and all.
        let a3 = try await world.phone(userA)
        _ = try await a3.core.sync()
        let pasted = await a3.core.pairingCode()
        approved = await modelA.pair(scanned: "  \(pasted)\n")
        XCTAssertTrue(approved)

        // With no connection a good code approves nothing, and says why.
        let a4 = try await world.phone(userA)
        _ = try await a4.core.sync()
        let later = await a4.core.pairingCode()
        network.down = true
        approved = await modelA.pair(scanned: later)
        XCTAssertFalse(approved)
        XCTAssertEqual(modelA.pairingResult, "No connection to the server.")
        network.down = false
        approved = await modelA.pair(scanned: later)
        XCTAssertTrue(approved)

        // The server offering another key than the screen showed: nothing
        // is approved, and both codes are named.
        XCTAssertEqual(
            ErrorText.describe(PairingError.Mismatch(deviceId: TestDevice.user(7), shown: "aaaa-bbbb-cccc", offered: "dddd-eeee-ffff")),
            "Nothing was approved: the server offers another key for that device (dddd-eeee-ffff) than the one its screen shows (aaaa-bbbb-cccc). Do not approve it by hand either."
        )
    }

    func testF78Devices() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let a2 = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Devices")
        try await addMember(a, b, g)
        try await addOwnDevice(a, a2, g)
        let modelA = await appModel(a)
        let membersA = MembersModel(context: modelA.context(for: g))
        await membersA.load()

        // The devices that hold the group's keys, as the server lists
        // them: whose, on what, with which code, and which is this one.
        let fromCore = try await a.core.listDevices(groupId: g)
        XCTAssertEqual(membersA.devices, fromCore)
        XCTAssertEqual(membersA.devices.count, 3)
        XCTAssertEqual(Set(membersA.devices.map(\.platform)), ["ios"])
        let (idA, idA2, idB) = (await a.core.deviceId(), await a2.core.deviceId(), await b.core.deviceId())
        let fingerprintA2 = await a2.core.fingerprint()
        XCTAssertEqual(Set(membersA.devices.map(\.deviceId)), [idA, idA2, idB])
        XCTAssertEqual(membersA.devices.filter(\.thisDevice).map(\.deviceId), [idA])
        XCTAssertEqual(membersA.devices.first { $0.deviceId == idA2 }?.fingerprint, fingerprintA2)
        XCTAssertEqual(membersA.devices.first { $0.deviceId == idB }?.userId, userB)

        // Removing is offered on one's own other devices only; another
        // member's is refused by the server.
        XCTAssertEqual(membersA.devices.filter(membersA.canRemove).map(\.deviceId), [idA2])
        do {
            try await membersA.removeDevice(idB)
            XCTFail("another member's device was removed")
        } catch {
            XCTAssertEqual((error as? CoreError)?.code, "permission_denied")
        }
        XCTAssertNotNil(membersA.lastError)
        XCTAssertEqual(membersA.devices.count, 3)

        // A removes the second device: the group it could read gets a new
        // key, B reads what is written after, and the removed device does not.
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])
        try await membersA.removeDevice(idA2)
        XCTAssertNil(membersA.lastError)
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        XCTAssertEqual(Set(membersA.devices.map(\.deviceId)), [idA, idB])
        let after = try await post(a, g, "after the phone was lost")
        _ = try await a.core.sync()
        _ = try await b.core.sync()
        let read = await b.core.readObject(groupId: g, id: after)
        XCTAssertEqual(read?.body, .post(Post(text: "after the phone was lost")))
        _ = try? await a2.core.sync()
        let unread = await a2.core.readObject(groupId: g, id: after)
        XCTAssertNil(unread)
        XCTAssertEqual(a2.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])
    }

    func testF79DeletingAndAdding() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Above")
        try await addMember(a, b, g)
        _ = try await b.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Bob", avatar: Data(), birthday: nil)))
        try await syncAll(b, a)
        let modelA = await appModel(a)
        let modelB = await appModel(b)

        // A member of the group above is added to a subgroup: offered to
        // the subgroup's admin, by the name they have above.
        let made = await modelA.createGroup(name: "The surprise", parentGroupId: g)
        let sub = try XCTUnwrap(made)
        let membersSub = MembersModel(context: modelA.context(for: sub))
        await membersSub.load()
        XCTAssertTrue(membersSub.canAdd)
        XCTAssertEqual(membersSub.candidates.map(\.userId), [userB])
        XCTAssertEqual(membersSub.candidates.map(\.name), ["Bob"])
        try await membersSub.add(userB)
        XCTAssertEqual(membersSub.rows.map(\.userId), [userA, userB])
        XCTAssertEqual(membersSub.rows.map(\.role), ["admin", "member"])
        XCTAssertTrue(membersSub.candidates.isEmpty)
        // Their phone asks for the subgroup's keys at its sync, a holder
        // approves, and they hold it.
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows.first { $0.id == sub }?.waiting, true)
        XCTAssertEqual(modelB.groupRows.first { $0.id == sub }?.isSubgroup, true)
        await modelA.refreshPending()
        XCTAssertEqual(modelA.pending.map(\.groupId), [sub])
        await modelA.approve(modelA.pending[0])
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows.first { $0.id == sub }?.waiting, false)
        XCTAssertEqual(modelB.groupRows.first { $0.id == sub }?.name, "The surprise")
        // A group of its own has nobody above to add from, and the core
        // refuses it; nor is anyone added as an admin.
        let membersTop = MembersModel(context: modelA.context(for: g))
        await membersTop.load()
        XCTAssertFalse(membersTop.canAdd)
        XCTAssertTrue(membersTop.candidates.isEmpty)
        let topLevel = await failure { try await a.core.addMember(groupId: g, userId: TestDevice.user(99), role: "member") }
        XCTAssertEqual(topLevel?.code, "failed_precondition")
        XCTAssertFalse(MembersModel(context: modelB.context(for: sub)).canAdd, "a member adds nobody")

        // Deleting a group is the admin's: a member is not offered it, and
        // is refused if they try.
        XCTAssertFalse(GroupSettingsModel(context: modelB.context(for: g)).context.isAdmin)
        let refused = await modelB.deleteGroup(g)
        XCTAssertFalse(refused)
        XCTAssertNotNil(modelB.lastError)
        XCTAssertEqual(modelB.groupRows.count, 2)
        // The admin's delete takes the group and its subgroup off the
        // list and off this phone.
        let deleted = await modelA.deleteGroup(g)
        XCTAssertTrue(deleted)
        XCTAssertEqual(modelA.groupRows, [])
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), [])
        XCTAssertEqual(a.storage.keys(prefix: "k/\(sub)/"), [])
        let nothing = await a.core.listObjects(groupId: g)
        XCTAssertEqual(nothing, [])
        // The other member's phone is told at its sync, and still holds both.
        await modelB.sync()
        XCTAssertEqual(Set(modelB.gone.map(\.id)), [g, sub])
        XCTAssertTrue(modelB.gone.allSatisfy(\.deleted))

        // Deleting one's account: out of everything, the phone emptied,
        // back at the sign-in.
        let alone = await modelA.createGroup(name: "Only me")
        XCTAssertNotNil(alone)
        XCTAssertEqual(modelA.groupRows.count, 1)
        let gone = await modelA.deleteAccount()
        XCTAssertTrue(gone)
        XCTAssertEqual(modelA.screen, .signIn)
        XCTAssertEqual(modelA.groupRows, [])
        XCTAssertEqual(a.storage.keys(prefix: "g/"), [])
        XCTAssertEqual(a.storage.keys(prefix: "k/"), [])
        let restored = try await a.core.restoreSession()
        XCTAssertNil(restored)
    }

    func testF67SideChats() async throws {
        let (userA, userB, userC) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let c = try await world.phone(userC)
        let g = try await newGroup(a, "Family")
        try await addMember(a, b, g)
        try await addMember(a, c, g)
        let modelA = await appModel(a)
        let modelB = await appModel(b)
        let modelC = await appModel(c)
        XCTAssertEqual(modelA.sideChats(of: g), [])

        // A starts a side chat with B: a subgroup whose profile says
        // `chat`. It is listed in the group's chat, not on the groups list.
        let made = await modelA.createSideChat(name: "A present for C", in: g, with: [userB])
        let side = try XCTUnwrap(made)
        XCTAssertNil(modelA.lastError)
        XCTAssertEqual(modelA.groupRows.map(\.id), [g])
        XCTAssertEqual(modelA.sideChats(of: g).map(\.id), [side])
        XCTAssertEqual(modelA.sideChats(of: g).map(\.name), ["A present for C"])
        XCTAssertEqual(modelA.groupKinds[side], .chat)
        let stored = await a.core.readObject(groupId: side, id: a.core.groupProfileId(groupId: side))
        XCTAssertEqual(stored?.body.groupProfile?.kind, .chat)

        // B is in it once a holder approved B's device; C never sees it.
        await modelB.sync()
        await modelA.refreshPending()
        XCTAssertEqual(modelA.pending.map(\.groupId), [side])
        await modelA.approve(modelA.pending[0])
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows.map(\.id), [g])
        XCTAssertEqual(modelB.sideChats(of: g).map(\.name), ["A present for C"])
        await modelC.sync()
        XCTAssertEqual(modelC.sideChats(of: g), [])
        XCTAssertEqual(modelC.groupRows.map(\.id), [g])

        // What is said there is not in the group's own chat, and is counted
        // as unread on the side chat until it is shown.
        let sideA = ChatModel(context: modelA.context(for: side))
        let secret = try await sideA.send("A bicycle?")
        await modelB.sync()
        XCTAssertEqual(modelB.sideChats(of: g).map(\.unread), [1])
        let groupChatB = ChatModel(context: modelB.context(for: g))
        await groupChatB.load()
        XCTAssertEqual(groupChatB.messages, [])
        let sideB = ChatModel(context: modelB.context(for: side))
        await sideB.load()
        XCTAssertEqual(sideB.messages.map(\.id), [secret])
        await b.core.markSeen(groupId: side, section: nil)
        await modelB.refreshUnread()
        XCTAssertEqual(modelB.sideChats(of: g).map(\.unread), [0])
        await modelC.sync()
        let unseen = await c.core.readObject(groupId: side, id: secret)
        XCTAssertNil(unseen)

        // Told in its settings that it is a group after all, it moves to
        // the groups list under its parent.
        let settings = GroupSettingsModel(context: modelA.context(for: side))
        await settings.load()
        try await settings.save(name: "A present for C", description: "", kind: .group, retentionMonths: nil, avatar: nil)
        XCTAssertEqual(modelA.sideChats(of: g), [])
        XCTAssertEqual(modelA.groupRows.map(\.id), [g, side])
        XCTAssertEqual(modelA.groupRows.map(\.isSubgroup), [false, true])
    }
}
