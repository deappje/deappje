import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Screens", the group's sections
/// (docs/01-deappje/03-testing.md, F65 and on): each scenario against the
/// model its screen draws from, over cores on the in-memory server.
@MainActor
final class SectionsFeatureTests: XCTestCase {
    private let world = World(seed: 17)

    /// A and B in a group B joined, as two phones.
    private func pair(_ name: String) async throws -> (a: Phone, b: Phone, g: Uuid) {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, name)
        try await addMember(a, b, g)
        return (a, b, g)
    }

    func testF65Sections() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Everything")
        // One thing for every section, written through the core.
        func make(_ body: ObjectBody) async throws {
            _ = try await a.core.createObject(groupId: g, parentId: nil, body: body)
        }
        try await make(.post(Post(text: "a post")))
        try await make(.message(Message(text: "a message", replyTo: nil)))
        try await make(.album(Album(title: "An album", coverPhotoId: nil)))
        try await make(.todoList(TodoList(title: "A list")))
        try await make(.note(Note(title: "A note")))
        try await make(.event(Event(title: "An event", starts: 10 * dayMs, ends: 10 * dayMs + hourMs, allDay: false, location: "", geo: nil, yearly: false)))
        try await make(.poll(Poll(question: "A poll?", kind: .choice, options: [PollOption(id: "00000000-0000-4000-8000-000000000001", text: "Yes", slot: nil, pos: 1)], multi: false, closesAt: nil)))
        try await a.core.createObjectWithId(groupId: g, id: a.core.generalPoolId(groupId: g), parentId: nil, body: .expensePool(ExpensePool(title: "General", archived: false)))
        try await make(.venue(Venue(name: "A place", category: .bar, address: "", geo: nil, url: "", notes: "")))
        _ = try await a.core.sync()

        let model = await appModel(a)
        let screen = GroupScreenModel(context: model.context(for: g))
        // The sections, in the one order of the screen map; the timeline first.
        XCTAssertEqual(screen.sections.map(\.title), ["Timeline", "Chat", "Photos", "Lists", "Notes", "Calendar", "Polls", "Money", "Places"])
        XCTAssertEqual(screen.sections, GroupSection.allCases)
        XCTAssertEqual(screen.section, .timeline)
        XCTAssertTrue(screen.context.isAdmin)

        // Each opens its list.
        await screen.open(.timeline)
        XCTAssertEqual(screen.timeline.posts.map(TimelineModel.text(of:)), ["a post"])
        await screen.open(.chat)
        XCTAssertEqual(screen.section, .chat)
        XCTAssertEqual(screen.chat.messages.map { $0.body.message?.text }, ["a message"])
        await screen.open(.photos)
        XCTAssertEqual(screen.photos.albums.map { $0.body.album?.title }, ["An album"])
        await screen.open(.lists)
        XCTAssertEqual(screen.lists.lists.map { $0.body.todoList?.title }, ["A list"])
        await screen.open(.notes)
        XCTAssertEqual(screen.notes.notes.map { $0.body.note?.title }, ["A note"])
        await screen.open(.calendar)
        XCTAssertEqual(screen.calendar.events.map { $0.body.event?.title }, ["An event"])
        await screen.open(.polls)
        XCTAssertEqual(screen.polls.polls.map { $0.body.poll?.question }, ["A poll?"])
        await screen.open(.money)
        XCTAssertEqual(screen.money.pools.map { $0.body.expensePool?.title }, ["General"])
        await screen.open(.places)
        XCTAssertEqual(screen.section, .places)
        XCTAssertEqual(screen.places.venues.map { $0.body.venue?.name }, ["A place"])
        // A section not opened yet has read nothing; the open one is the
        // one a sync's reload reads again.
        let fresh = GroupScreenModel(context: model.context(for: g))
        XCTAssertEqual(fresh.chat.messages, [])
        await fresh.load()
        XCTAssertEqual(fresh.timeline.posts.count, 1)
        XCTAssertEqual(fresh.chat.messages, [])
    }

    /// A picked image as the media step hands it over; the bytes are
    /// whatever the test says.
    private func image(_ seed: UInt8) -> PreparedImage {
        PreparedImage(full: Data((0..<2000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }), width: 640, height: 480, thumbnail: Data([seed, 2, 3, 4]), takenAtMs: nil)
    }

    func testF66TimelineRich() async throws {
        let (a, b, g) = try await pair("Rich")
        let timelineA = TimelineModel(context: context(a, g))
        let timelineB = TimelineModel(context: context(b, g))

        // B posts with a photo: A's timeline shows the post with the thumbnail.
        let picked = image(7)
        let p = try await timelineB.post("look at this", photos: [picked])
        await timelineA.settle()
        XCTAssertEqual(timelineA.posts.map(\.id), [p])
        let photos = timelineA.photos(of: p)
        XCTAssertEqual(photos.count, 1)
        XCTAssertEqual(photos[0].body.photo?.thumbnail, picked.thumbnail)
        XCTAssertEqual(photos[0].body.photo?.width, 640)
        XCTAssertEqual(photos[0].parentId, p)
        // The full size went through the core into the bucket, and comes back.
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(photos[0].id)/full"))
        let full = try await timelineA.fullImage(of: photos[0].id)
        XCTAssertEqual(full, picked.full)

        // A comment and a reaction show under it, on both phones.
        let c = try await timelineA.comment(on: p, text: "lovely")
        let r = try await timelineA.react(to: p, emoji: "❤️")
        XCTAssertEqual(timelineA.comments(of: p).map { $0.body.comment?.text }, ["lovely"])
        XCTAssertEqual(timelineA.reactions(of: p).map { $0.body.reaction?.emoji }, ["❤️"])
        XCTAssertEqual(timelineA.myReaction(on: p)?.id, r)
        await timelineB.settle()
        XCTAssertEqual(timelineB.comments(of: p).map(\.id), [c])
        XCTAssertEqual(timelineB.comments(of: p).map(timelineB.authorName), [String(a.userId.prefix(8))])
        XCTAssertEqual(timelineB.reactions(of: p).map { $0.body.reaction?.emoji }, ["❤️"])
        XCTAssertNil(timelineB.myReaction(on: p))
        // A second reaction by the same member replaces the first; another
        // member's stands beside it.
        _ = try await timelineA.react(to: p, emoji: "🎉")
        _ = try await timelineB.react(to: p, emoji: "👍")
        await timelineA.settle()
        XCTAssertEqual(Set(timelineA.reactions(of: p).compactMap { $0.body.reaction?.emoji }), ["🎉", "👍"])
        try await timelineA.removeReaction(from: p)
        XCTAssertEqual(timelineA.reactions(of: p).map { $0.body.reaction?.emoji }, ["👍"])

        // Another member's post offers no edit or delete; one's own does,
        // and so does one's own comment.
        let own = try await timelineA.post("mine")
        XCTAssertEqual(timelineA.posts.map(\.id), [own, p])
        XCTAssertEqual(timelineA.posts.map(timelineA.canChange), [true, false])
        XCTAssertTrue(timelineA.canChange(try XCTUnwrap(timelineA.comments(of: p).first)))
        await timelineB.settle()
        XCTAssertEqual(timelineB.posts.map(timelineB.canChange), [false, true])
        XCTAssertFalse(timelineB.canChange(try XCTUnwrap(timelineB.comments(of: p).first)))
        // A viewer is offered nothing to change, not even on their own.
        let viewer = TimelineModel(context: context(a, g, role: "viewer"))
        await viewer.load()
        XCTAssertEqual(viewer.posts.map(viewer.canChange), [false, false])

        // The author's delete takes the photo and the comment along.
        try await timelineB.delete(p)
        await timelineA.settle()
        XCTAssertEqual(timelineA.posts.map(\.id), [own])
        XCTAssertEqual(timelineA.snapshot.all(.photo), [])
        XCTAssertEqual(timelineA.snapshot.all(.comment), [])

        // A photo that cannot be uploaded takes its post back: nothing half
        // made stays in the outbox. (B was removed and has not synced yet;
        // the storage service refuses the upload.)
        try await a.core.removeMember(groupId: g, userId: b.userId)
        do {
            _ = try await timelineB.post("never sent", photos: [image(9)])
            XCTFail("a removed member's upload went through")
        } catch {
            XCTAssertEqual((error as? CoreError)?.code, "permission_denied")
        }
        XCTAssertNotNil(timelineB.lastError)
        XCTAssertEqual(timelineB.posts.map(\.id), [own])
        XCTAssertEqual(timelineB.snapshot.all(.photo), [])
    }
}
