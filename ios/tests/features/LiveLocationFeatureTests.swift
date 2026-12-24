import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, live location on a phone (docs/01-deappje/03-testing.md,
/// F99), over the core and the model server with the positioning in
/// memory: the test says where the phone is, the core decides what is
/// written, and the screens are asserted on their models. Until the map
/// draws pins, the other members' positions are text on the members
/// screen: who, how long ago and until when.
@MainActor
final class LiveLocationFeatureTests: XCTestCase {
    private let world = World(seed: 23)

    /// A (the admin) and B in a group B joined, each with a name in it.
    private func pair(_ name: String) async throws -> (a: Phone, b: Phone, g: Uuid) {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, name)
        try await addMember(a, b, g)
        _ = try await a.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Anna", avatar: Data(), birthday: nil)))
        _ = try await b.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Bob", avatar: Data(), birthday: nil)))
        try await syncAll(a, b, a)
        return (a, b, g)
    }

    /// The app as it starts over a phone, with its positioning and the
    /// world's clock, the timer stopped.
    private func started(_ phone: Phone, positions: MemoryPositionSource? = nil) async -> AppModel {
        let model = AppModel(core: phone.core, browser: NoBrowser(), positionSource: positions ?? MemoryPositionSource(), clock: world.clock)
        await model.start()
        model.deactivated()
        return model
    }

    /// Where the phone is now: a position taken at this moment.
    private func at(_ latitude: Double, _ longitude: Double) -> PositionFix {
        PositionFix(latitude: latitude, longitude: longitude, accuracyM: 8, atMs: world.clock.nowMs())
    }

    private let minute: Int64 = 60 * 1000

    func testF99SharingForASetTime() async throws {
        let (a, b, g) = try await pair("Camping")
        let phoneA = MemoryPositionSource()
        let modelA = await started(a, positions: phoneA)
        let modelB = await started(b)
        let membersB = MembersModel(context: modelB.context(for: g))

        // Nothing shared: no notice, no positioning, nobody on B's screen.
        XCTAssertEqual(modelA.sharingLines, [])
        XCTAssertFalse(phoneA.isRunning)
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions, [])

        // A shares for 15 minutes: the permission is asked, the notice
        // names the group and the end, with a stop, and the positioning
        // runs.
        let before = world.clock.nowMs()
        let shared = await modelA.positions.share(in: g, for: .quarterHour)
        XCTAssertTrue(shared)
        XCTAssertNil(modelA.positions.problem)
        XCTAssertEqual(phoneA.asked, 1)
        XCTAssertTrue(phoneA.isRunning)
        let share = try XCTUnwrap(modelA.positions.shares.first)
        XCTAssertEqual(modelA.positions.shares.map(\.groupId), [g])
        XCTAssertGreaterThanOrEqual(share.untilMs, before + 15 * minute)
        XCTAssertLessThan(share.untilMs, before + 16 * minute)
        let until = share.untilMs
        let end = PositionSharing.endText(until, now: world.clock.nowMs())
        XCTAssertEqual(modelA.sharingLines.map(\.text), ["Sharing your location with Camping until \(end)."])
        XCTAssertEqual(modelA.sharingLines.map(\.groupId), [g], "the stop is the group's")
        XCTAssertTrue(modelA.positions.isSharing(in: g))

        // The first position reaches the core, which writes it, and the
        // sync after it sends it: B sees who shares, how long ago the
        // position was taken and until when.
        let first = await phoneA.move(to: at(52.3731, 4.8922))
        XCTAssertTrue(first)
        XCTAssertEqual(modelA.positions.fixesHandled, 1)
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions.map(\.name), ["Anna"])
        XCTAssertEqual(membersB.sharedPositions.map(\.userId), [a.userId])
        XCTAssertEqual(membersB.sharedPositions.map(\.untilMs), [until])
        let seen = try XCTUnwrap(membersB.sharedPositions.first)
        XCTAssertLessThan(seen.ageMs, minute)
        XCTAssertEqual(membersB.said(seen), "Position taken just now, shared until \(end).")
        // A's own position is the notice's, not a line on A's screen.
        let membersA = MembersModel(context: modelA.context(for: g))
        await membersA.load()
        XCTAssertEqual(membersA.positions.map(\.mine), [true])
        XCTAssertEqual(membersA.sharedPositions, [])

        // Time passes with the phone still: B's screen says how long ago.
        world.clock.advance(ms: 2 * minute)
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions.map { PositionSharing.ageText($0.ageMs) }, ["2 minutes ago"])

        // A walks 300 metres: the position reaches the core while the
        // share runs, the core writes it, and B gets the new one.
        let recorded = try XCTUnwrap(membersB.positions.first?.recordedAtMs)
        let walked = await phoneA.move(to: at(52.3758, 4.8922))
        XCTAssertTrue(walked)
        XCTAssertEqual(modelA.positions.fixesHandled, 2)
        await modelB.sync()
        await membersB.load()
        XCTAssertGreaterThan(try XCTUnwrap(membersB.positions.first?.recordedAtMs), recorded)
        XCTAssertEqual(membersB.sharedPositions.map { PositionSharing.ageText($0.ageMs) }, ["just now"])

        // A stops: the notice goes, the positioning stops, and a position
        // reaches the core no more. B's screen no longer has A.
        await modelA.positions.stop(in: g)
        XCTAssertEqual(modelA.sharingLines, [])
        XCTAssertEqual(modelA.positions.shares, [])
        XCTAssertFalse(phoneA.isRunning)
        let afterStop = await phoneA.move(to: at(52.3800, 4.8922))
        XCTAssertFalse(afterStop)
        XCTAssertEqual(modelA.positions.fixesHandled, 2)
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions, [])
        XCTAssertEqual(membersB.positions, [])
    }

    func testF99TheEndOfAShare() async throws {
        let (a, b, g) = try await pair("Camping")
        let phoneA = MemoryPositionSource()
        let modelA = await started(a, positions: phoneA)
        let modelB = await started(b)
        let membersB = MembersModel(context: modelB.context(for: g))

        // Shared for 15 minutes and seen by B.
        let shared = await modelA.positions.share(in: g, for: .quarterHour)
        XCTAssertTrue(shared)
        _ = await phoneA.move(to: at(52.3731, 4.8922))
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions.map(\.name), ["Anna"])

        // Past its end, B shows it no more, whether or not A's phone has
        // taken it down yet: none past its end.
        world.clock.advance(ms: 16 * minute)
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions, [])
        // A's next sync ends the share (`sharingEnded`): the notice goes
        // and the positioning stops.
        await modelA.sync()
        XCTAssertEqual(modelA.sharingLines, [])
        XCTAssertFalse(phoneA.isRunning)
        let core = await a.core.sharing()
        XCTAssertEqual(core, [])

        // Shared for an hour: a position taken after its end ends it as
        // well, with the notice and the positioning.
        let again = await modelA.positions.share(in: g, for: .hour)
        XCTAssertTrue(again)
        XCTAssertTrue(phoneA.isRunning)
        _ = await phoneA.move(to: at(52.3731, 4.8922))
        world.clock.advance(ms: 61 * minute)
        let late = await phoneA.move(to: at(52.3758, 4.8922))
        XCTAssertTrue(late)
        XCTAssertEqual(modelA.sharingLines, [])
        XCTAssertFalse(phoneA.isRunning)
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.positions, [])
    }

    func testF99ThePermission() async throws {
        let (a, b, g) = try await pair("Camping")

        // Refused: nothing is shared, the positioning never runs, and the
        // phone says why.
        let refusing = MemoryPositionSource()
        refusing.access = .refused
        let modelB = await started(b, positions: refusing)
        let shared = await modelB.positions.share(in: g, for: .hour)
        XCTAssertFalse(shared)
        XCTAssertEqual(refusing.asked, 1)
        XCTAssertFalse(refusing.isRunning)
        XCTAssertEqual(modelB.positions.shares, [])
        XCTAssertEqual(modelB.sharingLines, [])
        XCTAssertEqual(modelB.positions.problem, "Your location is not shared: deappje may not use it. You can allow it in Settings, under deappje, Location.")
        let sharingB = await b.core.sharing()
        XCTAssertEqual(sharingB, [])
        // Location Services off for the whole phone: said so.
        refusing.access = .unavailable
        _ = await modelB.positions.share(in: g, for: .hour)
        XCTAssertEqual(modelB.positions.problem, "Your location is not shared: Location Services are off on this phone. You can turn them on in Settings, under Privacy and Security.")
        modelB.positions.problem = nil

        // Taken back while a share runs: every share stops, its position
        // is taken down, and the phone says why.
        let phoneA = MemoryPositionSource()
        let modelA = await started(a, positions: phoneA)
        _ = await modelA.positions.share(in: g, for: .hour)
        _ = await phoneA.move(to: at(52.3731, 4.8922))
        await phoneA.revoke()
        XCTAssertEqual(modelA.sharingLines, [])
        XCTAssertFalse(phoneA.isRunning)
        XCTAssertEqual(modelA.positions.problem, "Sharing your location stopped: deappje may no longer use it. You can allow it again in Settings, under deappje, Location.")
        await modelB.sync()
        let membersB = MembersModel(context: modelB.context(for: g))
        await membersB.load()
        XCTAssertEqual(membersB.positions, [])

        // A viewer shares nothing: the core refuses it, and it is said.
        let (userV, _, _) = world.users()
        let v = try await world.phone(userV)
        try await addMember(a, v, g, role: "viewer")
        let phoneV = MemoryPositionSource()
        let modelV = await started(v, positions: phoneV)
        let viewer = await modelV.positions.share(in: g, for: .quarterHour)
        XCTAssertFalse(viewer)
        XCTAssertFalse(phoneV.isRunning)
        XCTAssertNotNil(modelV.positions.problem)
    }

    func testF99SeveralGroupsAndSigningOut() async throws {
        let (a, b, g) = try await pair("Camping")
        let h = try await newGroup(a, "Family")
        let phoneA = MemoryPositionSource()
        let modelA = await started(a, positions: phoneA)

        // Two shares: one line each, each with its group, its end and its
        // stop. The positioning runs while either does.
        _ = await modelA.positions.share(in: g, for: .quarterHour)
        _ = await modelA.positions.share(in: h, for: .eightHours)
        XCTAssertEqual(phoneA.asked, 2)
        XCTAssertEqual(phoneA.starts, 1)
        XCTAssertEqual(Set(modelA.sharingLines.map(\.groupName)), ["Camping", "Family"])
        XCTAssertTrue(modelA.sharingLines.allSatisfy { $0.text.hasPrefix("Sharing your location with \($0.groupName) until ") })
        await modelA.positions.stop(in: g)
        XCTAssertEqual(modelA.sharingLines.map(\.groupName), ["Family"])
        XCTAssertTrue(phoneA.isRunning)

        // A share moved to a new end says the new one.
        _ = await modelA.positions.share(in: g, for: .hour)
        let moved = await modelA.positions.share(in: g, for: .eightHours)
        XCTAssertTrue(moved)
        let ends = Dictionary(uniqueKeysWithValues: modelA.positions.shares.map { ($0.groupId, $0.untilMs) })
        XCTAssertGreaterThan(try XCTUnwrap(ends[g]), world.clock.nowMs() + 7 * 60 * minute)

        // Signing out stops every share first and takes the positions
        // down: B sees nobody.
        _ = await phoneA.move(to: at(52.3731, 4.8922))
        let modelB = await started(b)
        let membersB = MembersModel(context: modelB.context(for: g))
        await membersB.load()
        XCTAssertEqual(membersB.sharedPositions.map(\.name), ["Anna"])
        await modelA.signOut()
        XCTAssertFalse(phoneA.isRunning)
        XCTAssertEqual(modelA.sharingLines, [])
        let kept = await a.core.sharing()
        XCTAssertEqual(kept, [])
        await modelB.sync()
        await membersB.load()
        XCTAssertEqual(membersB.positions, [])
    }

    func testF99WordsForTimes() {
        XCTAssertEqual(PositionSharing.ageText(0), "just now")
        XCTAssertEqual(PositionSharing.ageText(59_999), "just now")
        XCTAssertEqual(PositionSharing.ageText(60_000), "1 minute ago")
        XCTAssertEqual(PositionSharing.ageText(59 * 60_000), "59 minutes ago")
        XCTAssertEqual(PositionSharing.ageText(60 * 60_000), "1 hour ago")
        XCTAssertEqual(PositionSharing.ageText(61 * 60_000), "1 hour and 1 minute ago")
        XCTAssertEqual(PositionSharing.ageText(125 * 60_000), "2 hours and 5 minutes ago")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon: Int64 = 1_700_000_000_000 - (1_700_000_000_000 % 86_400_000) + 12 * 3_600_000
        let later = noon + 2 * 3_600_000
        XCTAssertFalse(PositionSharing.endText(later, now: noon, calendar: calendar).contains("tomorrow"))
        XCTAssertTrue(PositionSharing.endText(noon + 13 * 3_600_000, now: noon, calendar: calendar).hasSuffix(" tomorrow"))
    }
}
