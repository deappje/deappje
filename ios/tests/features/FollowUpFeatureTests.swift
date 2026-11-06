import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, the follow-ups of the core's second round as the screens
/// use them (docs/01-deappje/03-testing.md: F19, F52, F36 to F39, F44,
/// F54, F55): each scenario against the model its screen draws from.
@MainActor
final class FollowUpFeatureTests: XCTestCase {
    private let world = World(seed: 22)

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

    func testF39OneSectionsObjects() async throws {
        let (a, b, g) = try await pair("Sections")
        // Something of several kinds, most of it not the chat's.
        let chatA = ChatModel(context: context(a, g, role: "admin"))
        let listsA = ListsModel(context: context(a, g, role: "admin"))
        let notesA = NotesModel(context: context(a, g, role: "admin"))
        let message = try await chatA.send("hello")
        let list = try await listsA.createList(title: "Shopping")
        let item = try await listsA.addItem(to: list, text: "milk")
        let note = try await notesA.createNote(title: "Plan")
        let editor = notesA.editor(for: note)
        await editor.open()
        editor.text = "a body"
        try await editor.save()
        _ = try await post(a, g, "a post")
        _ = try await a.core.sync()

        // A section reads its own kinds of object out of the core, and the
        // members' profiles for their names: what `listObjectsOf` answers
        // for those, not the whole group.
        await chatA.load()
        let forChat = try await a.core.listObjectsOf(groupId: g, objectTypes: ["Message", "Photo", "MemberProfile"], parentId: nil)
        XCTAssertEqual(chatA.snapshot.objects, forChat)
        XCTAssertEqual(Set(chatA.snapshot.objects.map(\.kind)), [.message, .memberProfile])
        XCTAssertEqual(chatA.messages.map(\.id), [message])
        XCTAssertEqual(chatA.name(of: b.userId), "Bob")
        await listsA.load()
        XCTAssertEqual(Set(listsA.snapshot.objects.map(\.kind)), [.todoList, .todoItem, .memberProfile])
        XCTAssertEqual(listsA.items(of: list).map(\.id), [item])
        // The notes list opens no note's updates: the body is the core's to read.
        await notesA.load()
        XCTAssertEqual(Set(notesA.snapshot.objects.map(\.kind)), [.note, .memberProfile])
        let everything = await a.core.listObjects(groupId: g)
        XCTAssertGreaterThan(everything.count, chatA.snapshot.objects.count + 3)

        // A write that still waits is listed, as pending; the same views on
        // the other phone once both synced.
        world.server.setOffline(offline: true)
        let waiting = try await chatA.send("offline")
        XCTAssertEqual(chatA.messages.map(\.id), [message, waiting])
        XCTAssertEqual(chatA.messages.map(\.pending), [false, true])
        world.server.setOffline(offline: false)
        await chatA.settle()
        let chatB = ChatModel(context: context(b, g))
        await chatB.settle()
        XCTAssertEqual(chatB.messages, chatA.messages)
        // A deleted object, and what went with it, is not listed.
        try await listsA.delete(list)
        XCTAssertEqual(listsA.snapshot.all(.todoItem), [])
    }

    func testF54TheGeneralPool() async throws {
        let (a, b, g) = try await pair("Pools")
        let moneyA = MoneyModel(context: context(a, g, role: "admin"))
        let moneyB = MoneyModel(context: context(b, g))

        // Two phones open Money before either synced: each lets the core
        // make sure of the general pool, and there is one, titled General.
        world.server.setOffline(offline: true)
        try await moneyA.ensureGeneralPool()
        try await moneyB.ensureGeneralPool()
        XCTAssertEqual(moneyA.pools.map(MoneyModel.title(of:)), ["General"])
        XCTAssertEqual(moneyB.pools.map(MoneyModel.title(of:)), ["General"])
        world.server.setOffline(offline: false)
        await moneyA.settle()
        await moneyB.settle()
        await moneyA.settle()
        for money in [moneyA, moneyB] {
            XCTAssertEqual(money.pools.map(\.id), [money.generalPoolId])
            XCTAssertEqual(money.pools.map(MoneyModel.title(of:)), ["General"])
            XCTAssertEqual(money.pools.map(\.pending), [false])
        }
        // Asked again it writes nothing; a pool renamed meanwhile keeps its name.
        let seq = moneyA.pools[0].seq
        try await moneyA.ensureGeneralPool()
        XCTAssertEqual(moneyA.pools[0].seq, seq)
        try await moneyB.rename(moneyB.generalPoolId, title: "Shared")
        await moneyA.settle()
        try await moneyA.ensureGeneralPool()
        XCTAssertEqual(moneyA.pools.map(MoneyModel.title(of:)), ["Shared"])

        // A viewer makes none: the screen does not try, and the core
        // would refuse.
        let (userV, _, _) = world.users()
        let v = try await world.phone(userV)
        let h = try await newGroup(a, "No pool yet")
        try await addMember(a, v, h, role: "viewer")
        let viewer = MoneyModel(context: context(v, h, role: "viewer"))
        try await viewer.ensureGeneralPool()
        XCTAssertEqual(viewer.pools, [])
        let refused = await failure { try await v.core.ensureGeneralPool(groupId: h) }
        XCTAssertEqual(refused?.kind, "forbidden")
    }
}
