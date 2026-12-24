import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Conflicts" (docs/01-deappje/03-testing.md): the rebase
/// as a shell sees it, through the `SyncReport` and the rows.
final class ConflictsFeatureTests: XCTestCase {
    private let world = World(seed: 15)
    private let base = Event(title: "Dinner", starts: 1000, ends: 2000, allDay: false, location: "", geo: nil, yearly: false)

    private func pair(_ name: String) async throws -> (a: Phone, b: Phone, g: Uuid) {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, name)
        try await addMember(a, b, g)
        return (a, b, g)
    }

    private func event(_ change: (inout Event) -> Void) -> ObjectBody {
        var e = base
        change(&e)
        return .event(e)
    }

    private func album(_ title: String) -> ObjectBody {
        .album(Album(title: title, coverPhotoId: nil))
    }

    func testF40DifferentFields() async throws {
        let (a, b, g) = try await pair("Fields")
        let ev = try await a.core.createObject(groupId: g, parentId: nil, body: .event(base))
        try await syncAll(a, b)
        // Offline: A retitles, B places it.
        try await a.core.editObject(groupId: g, id: ev, body: event { $0.title = "Dinner at eight" })
        try await b.core.editObject(groupId: g, id: ev, body: event { $0.location = "The Pub" })
        _ = try await a.core.sync()
        let rebased = try await b.core.sync()
        XCTAssertEqual(rebased.invalid, [])
        XCTAssertTrue(rebased.changed.contains(g))
        _ = try await a.core.sync()
        let both = event {
            $0.title = "Dinner at eight"
            $0.location = "The Pub"
        }
        let atA = await a.core.readObject(groupId: g, id: ev)
        let atB = await b.core.readObject(groupId: g, id: ev)
        XCTAssertEqual(atA?.body, both)
        XCTAssertEqual(atB?.body, both)
        XCTAssertEqual(atB?.pending, false)
    }

    func testF41SameField() async throws {
        // An album: any member edits it (a post is its author's alone, F20).
        let (a, b, g) = try await pair("Same field")
        let al = try await a.core.createObject(groupId: g, parentId: nil, body: album("Summer"))
        try await syncAll(a, b)
        try await a.core.editObject(groupId: g, id: al, body: album("A's title"))
        try await b.core.editObject(groupId: g, id: al, body: album("B's title"))
        // A pushes first; B's push is the later one and wins the field.
        _ = try await a.core.sync()
        var atA = await a.core.readObject(groupId: g, id: al)
        XCTAssertEqual(atA?.body, album("A's title"))
        let rebased = try await b.core.sync()
        XCTAssertEqual(rebased.invalid, [])
        let atB = await b.core.readObject(groupId: g, id: al)
        XCTAssertEqual(atB?.pending, false)
        XCTAssertEqual(atB?.body, album("B's title"))
        // The loser's local view updates on its next sync.
        atA = await a.core.readObject(groupId: g, id: al)
        XCTAssertEqual(atA?.body, album("A's title"))
        let caught = try await a.core.sync()
        XCTAssertTrue(caught.changed.contains(g))
        atA = await a.core.readObject(groupId: g, id: al)
        XCTAssertEqual(atA?.body, album("B's title"))
    }

    func testF42EditVsDelete() async throws {
        // B's own post, which any member may delete.
        let (a, b, g) = try await pair("Edit vs delete")
        let p = try await post(b, g, "to go")
        try await syncAll(b, a)
        try await b.core.editObject(groupId: g, id: p, body: .post(Post(text: "to stay")))
        let edited = await b.core.readObject(groupId: g, id: p)
        XCTAssertEqual(edited?.pending, true)
        try await a.core.deleteObject(groupId: g, id: p)
        _ = try await a.core.sync()
        // B's edit meets the tombstone: dropped, reported by its object.
        let report = try await b.core.sync()
        XCTAssertEqual(report.editsDropped, [DroppedEdit(groupId: g, objectId: p)])
        XCTAssertTrue(report.changed.contains(g))
        XCTAssertEqual(report.invalid, [])
        XCTAssertEqual(report.failures, [])
        let gone = await b.core.readObject(groupId: g, id: p)
        XCTAssertNil(gone)
        let held = await b.core.listObjects(groupId: g)
        XCTAssertFalse(held.map(\.id).contains(p))
        // Nothing of it comes back: a further sync on either side changes nothing.
        let again = try await b.core.sync()
        XCTAssertFalse(again.changed.contains(g))
        XCTAssertEqual(again.editsDropped, [])
        let quiet = try await a.core.sync()
        XCTAssertFalse(quiet.changed.contains(g))
        let goneAtA = await a.core.readObject(groupId: g, id: p)
        XCTAssertNil(goneAtA)
    }

    func testF43InvalidRebase() async throws {
        let (a, b, g) = try await pair("Invalid rebase")
        let ev = try await a.core.createObject(groupId: g, parentId: nil, body: .event(base))
        try await syncAll(a, b)
        // Each edit is valid alone; together the end comes before the start.
        try await a.core.editObject(groupId: g, id: ev, body: event { $0.starts = 1500 })
        try await b.core.editObject(groupId: g, id: ev, body: event { $0.ends = 1200 })
        _ = try await a.core.sync()
        let parked = try await b.core.sync()
        XCTAssertEqual(parked.invalid, [InvalidWrite(groupId: g, objectId: ev, reason: "the event ends before it starts")])
        XCTAssertEqual(parked.failures, [])
        // Parked: B shows the merged result as pending; a further sync pushes
        // nothing of it (the report names it once, at the rebase).
        var atB = await b.core.readObject(groupId: g, id: ev)
        XCTAssertEqual(atB?.pending, true)
        XCTAssertEqual(atB?.body, event {
            $0.starts = 1500
            $0.ends = 1200
        })
        let further = try await b.core.sync()
        XCTAssertEqual(further.failures, [])
        atB = await b.core.readObject(groupId: g, id: ev)
        XCTAssertEqual(atB?.pending, true)
        _ = try await a.core.sync()
        var atA = await a.core.readObject(groupId: g, id: ev)
        XCTAssertEqual(atA?.body, event { $0.starts = 1500 })
        // Fixing the object clears it: the next sync pushes the fixed one.
        let fixed = event {
            $0.starts = 1500
            $0.ends = 3000
        }
        try await b.core.editObject(groupId: g, id: ev, body: fixed)
        let cleared = try await b.core.sync()
        XCTAssertEqual(cleared.invalid, [])
        atB = await b.core.readObject(groupId: g, id: ev)
        XCTAssertEqual(atB?.pending, false)
        _ = try await a.core.sync()
        atA = await a.core.readObject(groupId: g, id: ev)
        XCTAssertEqual(atA?.body, fixed)
        let ofA = await a.core.listObjects(groupId: g)
        let ofB = await b.core.listObjects(groupId: g)
        XCTAssertEqual(ofA, ofB)
    }
}
