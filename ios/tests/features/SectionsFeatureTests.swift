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
}
