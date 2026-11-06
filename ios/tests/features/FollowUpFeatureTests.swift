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

    /// The app as it starts over a phone, its timer stopped.
    private func started(_ phone: Phone) async -> AppModel {
        let model = AppModel(core: phone.core, browser: NoBrowser())
        await model.start()
        model.deactivated()
        return model
    }

    private let lastHeard = "Offline. This is what the phone last heard. What you write is kept and sent when the connection is back."

    func testF52OfflineStart() async throws {
        let (a, b, g) = try await pair("Camping")
        _ = try await post(a, g, "Tent is packed")
        try await syncAll(a, b)

        // With the server there, the app starts on what it says.
        let online = await started(b)
        XCTAssertEqual(online.state, .signedIn(userId: b.userId))
        XCTAssertTrue(online.groupsFresh)
        XCTAssertNil(online.offlineNote)

        // Reopened without a network, it opens on what the phone holds:
        // the person is who last signed in, the groups are as last heard,
        // and the screen says so. No error, no sign-in screen.
        world.server.setOffline(offline: true)
        let model = await started(world.restarted(b))
        XCTAssertEqual(model.state, .signedIn(userId: b.userId))
        XCTAssertEqual(model.screen, .groups)
        XCTAssertTrue(model.offline)
        XCTAssertFalse(model.groupsFresh)
        XCTAssertEqual(model.offlineNote, lastHeard)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.groupRows.map(\.name), ["Camping"])
        XCTAssertEqual(model.groupRows.map(\.role), ["member"])
        XCTAssertEqual(model.groupRows.map(\.waiting), [false])
        // The group's screen shows what the phone holds.
        let timeline = TimelineModel(context: model.context(for: g))
        await timeline.load()
        XCTAssertEqual(timeline.posts.map { $0.body.post?.text }, ["Tent is packed"])
        XCTAssertEqual(timeline.name(of: a.userId), "Anna")
        // What is written is kept.
        let written = try await timeline.post("Written in the tunnel")
        XCTAssertEqual(timeline.posts.first?.id, written)
        XCTAssertEqual(timeline.posts.first?.pending, true)
        XCTAssertTrue(model.offline)
        XCTAssertNil(model.lastError)

        // Back online, the next sync asks the server who this is, registers
        // the device, lands the write, and what is shown is fresh again.
        world.server.setOffline(offline: false)
        await model.sync()
        XCTAssertEqual(model.state, .signedIn(userId: b.userId))
        XCTAssertFalse(model.offline)
        XCTAssertTrue(model.groupsFresh)
        XCTAssertNil(model.offlineNote)
        XCTAssertNil(model.lastError)
        await timeline.load()
        XCTAssertEqual(timeline.posts.first?.pending, false)
        _ = try await a.core.sync()
        let arrived = await a.core.readObject(groupId: g, id: written)
        XCTAssertEqual(arrived?.body, .post(Post(text: "Written in the tunnel")))

        // With only the sign-in service down the app starts the same, and
        // a sync still goes: nothing is said to be offline.
        world.server.setOutageOf(part: .kratos, outage: true)
        let halfway = await started(world.restarted(b))
        XCTAssertEqual(halfway.state, .signedIn(userId: b.userId))
        XCTAssertFalse(halfway.offline)
        XCTAssertTrue(halfway.groupsFresh)
        XCTAssertEqual(halfway.groupRows.map(\.name), ["Camping"])
        world.server.setOutageOf(part: .kratos, outage: false)

        // The server ended the session while the phone could not hear it:
        // the app starts as who last signed in, and the first sync that
        // reaches the server signs the phone out and shows nobody's groups.
        world.server.setOffline(offline: true)
        let ended = await started(world.restarted(b))
        XCTAssertEqual(ended.state, .signedIn(userId: b.userId))
        XCTAssertEqual(ended.groupRows.map(\.name), ["Camping"])
        world.server.signOut(token: b.token)
        world.server.setOffline(offline: false)
        await ended.sync()
        XCTAssertEqual(ended.state, .signedOut)
        XCTAssertEqual(ended.screen, .signIn)
        XCTAssertEqual(ended.groupRows, [])
        XCTAssertEqual(ended.lastError, "You are signed out.")
        // And nobody is remembered after, offline either.
        world.server.setOffline(offline: true)
        let nobody = await started(world.restarted(b))
        XCTAssertEqual(nobody.state, .signedOut)
        XCTAssertEqual(nobody.groupRows, [])
        XCTAssertNil(nobody.lastError)
        world.server.setOffline(offline: false)

        // A phone that never heard who its session is, and cannot ask, is
        // nobody's: the sign-in screen, with the core's reason under it.
        let (userC, _, _) = world.users()
        let c = try await world.phone(userC)
        world.server.signIn(token: "tok-never-answered", userId: userC)
        await c.core.setSessionToken(token: "tok-never-answered")
        world.server.setOffline(offline: true)
        let unknown = await started(world.restarted(c))
        XCTAssertEqual(unknown.state, .signedOut)
        XCTAssertEqual(unknown.groupRows, [])
        XCTAssertNotNil(unknown.lastError)
        // Asked again with the server there, the same session signs in.
        world.server.setOffline(offline: false)
        let known = await started(world.restarted(c))
        XCTAssertEqual(known.state, .signedIn(userId: userC))
        XCTAssertNil(known.lastError)
    }

    func testF19AsLastHeard() async throws {
        let (a, b, g) = try await pair("Family")
        let (userV, _, _) = world.users()
        let v = try await world.phone(userV)
        try await addMember(a, v, g, role: "viewer")
        _ = try await post(a, g, "Read only for some")
        try await syncAll(v, a, b, v)

        // The members, fresh: the screen says nothing.
        let modelV = await started(v)
        let members = MembersModel(context: modelV.context(for: g))
        await members.load()
        XCTAssertTrue(members.membersFresh)
        XCTAssertNil(members.staleNote)
        XCTAssertEqual(members.rows.map(\.displayName), ["Anna", "Bob", nil])

        // The viewer's phone reopened without a network: the role is as
        // last heard, so no write is offered, and the core refuses one.
        world.server.setOffline(offline: true)
        let reopened = world.restarted(v)
        let offline = await started(reopened)
        XCTAssertEqual(offline.groupRows.map(\.role), ["viewer"])
        XCTAssertFalse(offline.groupsFresh)
        let context = offline.context(for: g)
        XCTAssertEqual(context.role, "viewer")
        XCTAssertFalse(context.canWrite)
        let screen = GroupScreenModel(context: context)
        await screen.load()
        XCTAssertFalse(screen.timeline.context.canWrite)
        XCTAssertEqual(screen.timeline.posts.map { $0.body.post?.text }, ["Read only for some"])
        let refused = await failure { try await reopened.core.createObject(groupId: g, parentId: nil, body: .post(Post(text: "no"))) }
        XCTAssertEqual(refused?.kind, "forbidden")
        // The members as last heard, with their names and roles, said to
        // be not fresh.
        let stale = MembersModel(context: context)
        await stale.load()
        XCTAssertEqual(stale.rows.map(\.displayName), ["Anna", "Bob", nil])
        XCTAssertEqual(stale.rows.map(\.role), ["admin", "member", "viewer"])
        XCTAssertFalse(stale.membersFresh)
        XCTAssertEqual(stale.staleNote, "The server cannot be reached. These are the members as this phone last heard them.")
        XCTAssertEqual(stale.context.role, "viewer")

        // The same with only the group service down.
        world.server.setOffline(offline: false)
        world.server.setOutageOf(part: .group, outage: true)
        let partly = await started(world.restarted(v))
        XCTAssertEqual(partly.groupRows.map(\.role), ["viewer"])
        XCTAssertFalse(partly.groupsFresh)
        XCTAssertTrue(partly.offline)
        XCTAssertEqual(partly.offlineNote, lastHeard)
        world.server.setOutageOf(part: .group, outage: false)

        // A role changed while the phone could not hear is as last heard
        // until the server answers: then the screens offer what it allows.
        try await a.core.setMemberRole(groupId: g, userId: v.userId, role: "member")
        await partly.sync()
        XCTAssertTrue(partly.groupsFresh)
        XCTAssertNil(partly.offlineNote)
        XCTAssertEqual(partly.groupRows.map(\.role), ["member"])
        XCTAssertTrue(partly.context(for: g).canWrite)
        await stale.load()
        XCTAssertTrue(stale.membersFresh)
        XCTAssertNil(stale.staleNote)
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

    func testF38TypedOnWhileASaveRan() async throws {
        let (a, b, g) = try await pair("Typing")
        let notesA = NotesModel(context: context(a, g, role: "admin"))
        let note = try await notesA.createNote(title: "Plan")
        let first = notesA.editor(for: note)
        await first.open()
        first.text = "one\n"
        try await first.save()
        await first.close()
        _ = try await b.core.sync()

        // The same core, under a person who goes on typing while a save
        // is at the core: the screen takes keystrokes meanwhile.
        let typing = TypingCore(unsafeFromHandle: a.core.uniffiCloneHandle())
        let editor = NoteEditor(context: GroupContext(core: typing, groupId: g, userId: a.userId, role: "admin"), noteId: note)
        await editor.open()
        XCTAssertEqual(editor.text, "one\n")

        // B writes a line and A's phone pulls it under the open editor.
        let editorB = NotesModel(context: context(b, g)).editor(for: note)
        await editorB.open()
        editorB.text = "zero\none\n"
        try await editorB.save()
        _ = try await a.core.sync()

        // A typed "two", the save goes to the core, and before it answers
        // A has typed "three" as well.
        editor.text = "one\ntwo\n"
        typing.whileSaving = { editor.text = "one\ntwo\nthree\n" }
        let wrote = try await editor.commit()
        typing.whileSaving = nil
        XCTAssertTrue(wrote)
        // What was typed meanwhile is not replaced by the answer, and the
        // editor knows it still holds words the core has not seen.
        XCTAssertEqual(editor.text, "one\ntwo\nthree\n")
        XCTAssertEqual(editor.saved, "one\ntwo\n")
        XCTAssertTrue(editor.isDirty)

        // The next save sends only what came after, from the editor's own
        // session, and the screen then shows everyone's words: B's line,
        // both of A's, nothing twice.
        let updates = try await a.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: note).count
        let wroteMore = try await editor.commit()
        XCTAssertTrue(wroteMore)
        XCTAssertEqual(editor.text, "zero\none\ntwo\nthree\n")
        XCTAssertFalse(editor.isDirty)
        let updatesAfter = try await a.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: note).count
        XCTAssertEqual(updatesAfter, updates + 1)
        let stored = try await a.core.readNote(groupId: g, noteId: note)
        XCTAssertEqual(stored, "zero\none\ntwo\nthree\n")

        // A session the core no longer holds (it keeps the newest 64): the
        // editor opens the note again and the words still go in.
        for _ in 0..<70 {
            let other = try await a.core.openNote(groupId: g, noteId: note)
            _ = other
        }
        editor.text += "four\n"
        let wroteAgain = try await editor.commit()
        XCTAssertTrue(wroteAgain)
        XCTAssertNil(editor.lastError)
        XCTAssertEqual(editor.text, "zero\none\ntwo\nthree\nfour\n")
        _ = try await a.core.sync()
        _ = try await b.core.sync()
        await editorB.refresh()
        XCTAssertEqual(editorB.text, "zero\none\ntwo\nthree\nfour\n")

        // A note deleted under an open editor: the save says so, and the
        // screen keeps the person's words.
        try await notesA.delete(note)
        editor.text += "five\n"
        let gone = await failure { try await editor.commit() }
        XCTAssertEqual(gone?.kind, "unknown")
        XCTAssertNotNil(editor.lastError)
        XCTAssertEqual(editor.text, "zero\none\ntwo\nthree\nfour\nfive\n")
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

/// A phone's core as the test world made it (the same Rust object), under
/// a person who types while a note's save is at the core.
private final class TypingCore: Core, @unchecked Sendable {
    @MainActor var whileSaving: (@MainActor () -> Void)?

    override func saveNoteSession(sessionId: Uuid, text: String) async throws -> NoteSession {
        let answered = try await super.saveNoteSession(sessionId: sessionId, text: text)
        await MainActor.run { whileSaving?() }
        return answered
    }
}
