import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Object types" (docs/01-deappje/03-testing.md): one
/// scenario per type, each create, `readObject`, `listObjects` by type, edit
/// where the strategy allows, delete, and the other device seeing each step.
/// The fields are the core's (docs/01-deappje/06-object-types.md).
final class ObjectsFeatureTests: XCTestCase {
    private let world = World(seed: 14)

    private struct Pair {
        let a: Phone
        let b: Phone
        let g: Uuid
        let userA: Uuid
        let userB: Uuid
        let userC: Uuid
    }

    /// A and B in a group B joined; every step below is seen from the other
    /// device after a sync.
    private func pair(_ name: String) async throws -> Pair {
        let (userA, userB, userC) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, name)
        try await addMember(a, b, g)
        return Pair(a: a, b: b, g: g, userA: userA, userB: userB, userC: userC)
    }

    private func photo(_ by: Phone, _ g: Uuid, _ parent: Uuid, _ caption: String = "") async throws -> Uuid {
        try await by.core.createObject(groupId: g, parentId: parent, body: .photo(Photo(width: 640, height: 480, takenAt: nil, caption: caption, thumbnail: Data([1, 2, 3]), full: nil)))
    }

    private func read(_ phone: Phone, _ g: Uuid, _ id: Uuid) async -> ObjectView? {
        await phone.core.readObject(groupId: g, id: id)
    }

    private func list(_ phone: Phone, _ g: Uuid, _ kind: ObjectKind) async -> [ObjectView] {
        await phone.core.listObjects(groupId: g).of(kind)
    }

    private func refused(_ operation: () async throws -> Void) async -> String? {
        await failure(operation)?.kind
    }

    func testF20Post() async throws {
        let w = try await pair("Posts")
        let (a, b, g) = (w.a, w.b, w.g)
        let p = try await post(a, g, "hello")
        let mine = await read(a, g, p)
        XCTAssertEqual(mine?.id, p)
        XCTAssertEqual(mine?.author, w.userA)
        XCTAssertEqual(mine?.pending, true)
        XCTAssertEqual(mine?.seq, 0)
        XCTAssertEqual(mine?.body, .post(Post(text: "hello")))
        XCTAssertNil(mine?.parentId)
        XCTAssertEqual(mine?.editedAtMs, mine?.authoredAtMs)
        try await syncAll(a, b)
        var seen = await read(b, g, p)
        XCTAssertEqual(seen?.author, w.userA)
        XCTAssertEqual(seen?.pending, false)
        XCTAssertEqual(seen?.body, .post(Post(text: "hello")))
        var posts = await list(b, g, .post)
        XCTAssertEqual(posts.map(\.id), [p])

        // The author's device edits; the other sees the edit and its time.
        try await a.core.editObject(groupId: g, id: p, body: .post(Post(text: "hello, edited")))
        try await syncAll(a, b)
        seen = await read(b, g, p)
        XCTAssertEqual(seen?.body, .post(Post(text: "hello, edited")))
        XCTAssertGreaterThan(seen?.editedAtMs ?? 0, seen?.authoredAtMs ?? .max)
        XCTAssertEqual(seen?.authoredAtMs, mine?.authoredAtMs)
        // Another member's edit is refused: only the author's devices edit a
        // post; others add children.
        let others = await refused { try await b.core.editObject(groupId: g, id: p, body: .post(Post(text: "B's words"))) }
        XCTAssertEqual(others, "forbidden")
        seen = await read(b, g, p)
        XCTAssertEqual(seen?.pending, false)
        XCTAssertEqual(seen?.body, .post(Post(text: "hello, edited")))

        // A comment and a photo under it, from B; A's delete takes them along.
        let c = try await b.core.createObject(groupId: g, parentId: p, body: .comment(Comment(text: "nice")))
        let ph = try await photo(b, g, p)
        try await syncAll(b, a)
        let commentAtA = await read(a, g, c)
        let photoAtA = await read(a, g, ph)
        XCTAssertEqual(commentAtA?.parentId, p)
        XCTAssertEqual(photoAtA?.parentId, p)
        try await a.core.deleteObject(groupId: g, id: p)
        for id in [p, c, ph] {
            let gone = await read(a, g, id)
            XCTAssertNil(gone)
        }
        try await syncAll(a, b)
        for id in [p, c, ph] {
            let gone = await read(b, g, id)
            XCTAssertNil(gone)
        }
        posts = await list(b, g, .post)
        let comments = await list(b, g, .comment)
        XCTAssertEqual(posts, [])
        XCTAssertEqual(comments, [])
    }

    func testF21Comment() async throws {
        let w = try await pair("Comments")
        let (a, b, g) = (w.a, w.b, w.g)
        let p = try await post(a, g, "a post")
        let ph = try await photo(a, g, p)
        let v = try await a.core.createObject(groupId: g, parentId: nil, body: .venue(Venue(name: "The Pub", category: .pub, address: "", geo: nil, url: "", notes: "")))
        try await syncAll(a, b)
        let c1 = try await b.core.createObject(groupId: g, parentId: p, body: .comment(Comment(text: "on the post")))
        let c2 = try await b.core.createObject(groupId: g, parentId: ph, body: .comment(Comment(text: "on the photo")))
        let c3 = try await b.core.createObject(groupId: g, parentId: v, body: .comment(Comment(text: "on the venue")))
        let orphan = await refused { _ = try await b.core.createObject(groupId: g, parentId: nil, body: .comment(Comment(text: "orphan"))) }
        XCTAssertEqual(orphan, "invalid")
        let blank = await refused { _ = try await b.core.createObject(groupId: g, parentId: p, body: .comment(Comment(text: "  "))) }
        XCTAssertEqual(blank, "invalid")
        try await syncAll(b, a)
        let seen = await list(a, g, .comment)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: seen.map { ($0.id, $0.parentId) }), [c1: p, c2: ph, c3: v])
        XCTAssertTrue(seen.allSatisfy { $0.author == w.userB })

        try await b.core.editObject(groupId: g, id: c1, body: .comment(Comment(text: "on the post, edited")))
        try await syncAll(b, a)
        let edited = await read(a, g, c1)
        XCTAssertEqual(edited?.body, .comment(Comment(text: "on the post, edited")))

        // Each goes with its parent.
        try await a.core.deleteObject(groupId: g, id: v)
        try await a.core.deleteObject(groupId: g, id: ph)
        try await syncAll(a, b)
        let goneWithVenue = await read(b, g, c3)
        let goneWithPhoto = await read(b, g, c2)
        let kept = await read(b, g, c1)
        XCTAssertNil(goneWithVenue)
        XCTAssertNil(goneWithPhoto)
        XCTAssertEqual(kept?.parentId, p)
        try await b.core.deleteObject(groupId: g, id: c1)
        try await syncAll(b, a)
        let none = await list(a, g, .comment)
        let thePost = await read(a, g, p)
        XCTAssertEqual(none, [])
        XCTAssertNotNil(thePost)
    }

    func testF22Reaction() async throws {
        let w = try await pair("Reactions")
        let (a, b, g) = (w.a, w.b, w.g)
        let p = try await post(a, g, "react to this")
        try await syncAll(a, b)
        // The core derives the per-user singleton id: UUIDv5(parent, user).
        let r1 = try await a.core.createObject(groupId: g, parentId: p, body: .reaction(Reaction(emoji: "👍")))
        XCTAssertEqual(r1, uuidV5(namespace: p, name: uuidBytes(w.userA)))
        try await syncAll(a, b)
        var seen = await read(b, g, r1)
        XCTAssertEqual(seen?.parentId, p)
        XCTAssertEqual(seen?.author, w.userA)
        XCTAssertEqual(seen?.body, .reaction(Reaction(emoji: "👍")))

        // A second createObject by the same user edits the same object: one
        // reaction per user per target; nobody else edits it.
        let again = try await a.core.createObject(groupId: g, parentId: p, body: .reaction(Reaction(emoji: "❤️")))
        XCTAssertEqual(again, r1)
        var ofA = await list(a, g, .reaction).filter { $0.parentId == p && $0.author == w.userA }
        XCTAssertEqual(ofA.count, 1)
        XCTAssertEqual(ofA[0].body.reaction?.emoji, "❤️")
        let others = await refused { try await b.core.editObject(groupId: g, id: r1, body: .reaction(Reaction(emoji: "x"))) }
        XCTAssertEqual(others, "forbidden")
        try await syncAll(a, b)
        ofA = await list(b, g, .reaction).filter { $0.parentId == p && $0.author == w.userA }
        XCTAssertEqual(ofA.count, 1)
        seen = await read(b, g, r1)
        XCTAssertEqual(seen?.body.reaction?.emoji, "❤️")

        // Two users' reactions are two objects; A's other device reads both.
        let r2 = try await b.core.createObject(groupId: g, parentId: p, body: .reaction(Reaction(emoji: "😂")))
        XCTAssertEqual(r2, uuidV5(namespace: p, name: uuidBytes(w.userB)))
        XCTAssertNotEqual(r2, r1)
        try await syncAll(b, a)
        let both = await list(a, g, .reaction)
        XCTAssertEqual(Set(both.map(\.id)), [r1, r2])
        let a2 = try await world.phone(w.userA)
        try await addOwnDevice(a, a2, g)
        let atA2 = await list(a2, g, .reaction)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: atA2.map { ($0.id, $0.author) }), [r1: w.userA, r2: w.userB])
        let empty = await refused { _ = try await a.core.createObject(groupId: g, parentId: p, body: .reaction(Reaction(emoji: ""))) }
        XCTAssertEqual(empty, "invalid")

        try await b.core.deleteObject(groupId: g, id: r2)
        try await syncAll(b, a)
        let gone = await read(a, g, r2)
        let kept = await read(a, g, r1)
        XCTAssertNil(gone)
        XCTAssertNotNil(kept)
    }

    func testF23Photo() async throws {
        let w = try await pair("Photos")
        let (a, b, g) = (w.a, w.b, w.g)
        let p = try await post(a, g, "with a photo")
        try await syncAll(a, b)
        let thumbnail = Data((0..<64).map { UInt8(($0 * 7) % 256) })
        let ph = try await b.core.createObject(groupId: g, parentId: p, body: .photo(Photo(width: 640, height: 480, takenAt: nil, caption: "us", thumbnail: thumbnail, full: nil)))
        let sizeless = await refused { _ = try await b.core.createObject(groupId: g, parentId: p, body: .photo(Photo(width: 0, height: 480, takenAt: nil, caption: "", thumbnail: Data(), full: nil))) }
        XCTAssertEqual(sizeless, "invalid")
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        let file = try await b.core.uploadFile(groupId: g, objectId: ph, slot: "full", bytes: bytes)
        XCTAssertEqual(file.slot, "full")
        XCTAssertEqual(file.size, 1000 + 24 + 16)
        XCTAssertEqual(file.sha256.count, 32)
        XCTAssertEqual(file.contentKey.count, 32)
        let blob = "g/\(g)/o/\(ph)/full"
        XCTAssertTrue(world.server.hasBlob(key: blob))
        try await b.core.editObject(groupId: g, id: ph, body: .photo(Photo(width: 640, height: 480, takenAt: nil, caption: "us", thumbnail: thumbnail, full: file)))
        try await syncAll(b, a)

        let seen = await read(a, g, ph)
        XCTAssertEqual(seen?.parentId, p)
        XCTAssertEqual(seen?.author, w.userB)
        XCTAssertEqual(seen?.pending, false)
        let fields = try XCTUnwrap(seen?.body.photo)
        XCTAssertEqual(fields.thumbnail, thumbnail)
        XCTAssertEqual(fields.full, file)
        XCTAssertEqual([fields.width, fields.height], [640, 480])
        XCTAssertEqual(fields.caption, "us")
        let downloaded = try await a.core.downloadFile(groupId: g, objectId: ph, file: try XCTUnwrap(fields.full))
        XCTAssertEqual(downloaded, bytes)
        var photos = await list(a, g, .photo)
        XCTAssertEqual(photos.map(\.id), [ph])
        // The caption is the photo's editable part.
        var captioned = fields
        captioned.caption = "all of us"
        try await a.core.editObject(groupId: g, id: ph, body: .photo(captioned))
        try await syncAll(a, b)
        let atB = await read(b, g, ph)
        XCTAssertEqual(atB?.body.photo?.caption, "all of us")
        XCTAssertEqual(atB?.body.photo?.full, file)

        // The file goes from the bucket once the tombstone is pushed.
        try await b.core.deleteObject(groupId: g, id: ph)
        XCTAssertTrue(world.server.hasBlob(key: blob))
        try await syncAll(b, a)
        XCTAssertFalse(world.server.hasBlob(key: blob))
        let gone = await read(a, g, ph)
        XCTAssertNil(gone)
        photos = await list(a, g, .photo)
        XCTAssertEqual(photos, [])
    }

    func testF24Album() async throws {
        let w = try await pair("Albums")
        let (a, b, g) = (w.a, w.b, w.g)
        let al = try await a.core.createObject(groupId: g, parentId: nil, body: .album(Album(title: "Summer", coverPhotoId: nil)))
        let untitled = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .album(Album(title: " ", coverPhotoId: nil))) }
        XCTAssertEqual(untitled, "invalid")
        let ph1 = try await photo(a, g, al, "beach")
        let ph2 = try await photo(a, g, al, "hills")
        try await syncAll(a, b)
        let seen = await read(b, g, al)
        XCTAssertEqual(seen?.body, .album(Album(title: "Summer", coverPhotoId: nil)))
        let photos = await list(b, g, .photo)
        XCTAssertEqual(photos.map(\.parentId), [al, al])
        let albums = await list(b, g, .album)
        XCTAssertEqual(albums.map(\.id), [al])

        // Offline: A renames, B picks a cover; the rebase keeps both.
        try await a.core.editObject(groupId: g, id: al, body: .album(Album(title: "Summer 2026", coverPhotoId: nil)))
        try await b.core.editObject(groupId: g, id: al, body: .album(Album(title: "Summer", coverPhotoId: ph1)))
        _ = try await a.core.sync()
        let rebased = try await b.core.sync()
        XCTAssertEqual(rebased.invalid, [])
        _ = try await a.core.sync()
        let merged = ObjectBody.album(Album(title: "Summer 2026", coverPhotoId: ph1))
        let atA = await read(a, g, al)
        let atB = await read(b, g, al)
        XCTAssertEqual(atA?.body, merged)
        XCTAssertEqual(atB?.body, merged)

        try await a.core.deleteObject(groupId: g, id: al)
        try await syncAll(a, b)
        for id in [al, ph1, ph2] {
            let gone = await read(b, g, id)
            XCTAssertNil(gone)
        }
    }

    func testF25TodoListAndItems() async throws {
        let w = try await pair("Todos")
        let (a, b, g) = (w.a, w.b, w.g)
        let list = try await a.core.createObject(groupId: g, parentId: nil, body: .todoList(TodoList(title: "Shopping")))
        func item(_ text: String, _ pos: Double) async throws -> Uuid {
            try await a.core.createObject(groupId: g, parentId: list, body: .todoItem(TodoItem(text: text, done: false, assignee: nil, due: nil, pos: pos)))
        }
        let i1 = try await item("milk", 1)
        let i2 = try await item("eggs", 2)
        let i3 = try await item("bread", 3)
        let orphan = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .todoItem(TodoItem(text: "orphan", done: false, assignee: nil, due: nil, pos: 1))) }
        XCTAssertEqual(orphan, "invalid")
        try await syncAll(a, b)
        func ordered(_ by: Phone) async -> [String] {
            await self.list(by, g, .todoItem)
                .filter { $0.parentId == list }
                .compactMap { $0.body.todoItem }
                .sorted { $0.pos < $1.pos }
                .map(\.text)
        }
        func current(_ by: Phone, _ id: Uuid) async throws -> TodoItem {
            let row = await read(by, g, id)
            return try XCTUnwrap(row?.body.todoItem)
        }
        var order = await ordered(b)
        XCTAssertEqual(order, ["milk", "eggs", "bread"])

        // Tick and untick the same item offline. A boolean changes from one
        // base in one direction only, so the ticks agree; the later push
        // settles the field, and B's assignee is kept beside A's tick.
        var ticked = try await current(a, i1)
        ticked.done = true
        try await a.core.editObject(groupId: g, id: i1, body: .todoItem(ticked))
        var assigned = try await current(b, i1)
        assigned.done = true
        assigned.assignee = w.userB
        try await b.core.editObject(groupId: g, id: i1, body: .todoItem(assigned))
        _ = try await a.core.sync()
        let rebased = try await b.core.sync()
        XCTAssertEqual(rebased.invalid, [])
        _ = try await a.core.sync()
        for phone in [a, b] {
            let now = try await current(phone, i1)
            XCTAssertTrue(now.done)
            XCTAssertEqual(now.assignee, w.userB)
        }
        // The untick, from the ticked base, lands on the other device.
        var unticked = try await current(b, i1)
        unticked.done = false
        try await b.core.editObject(groupId: g, id: i1, body: .todoItem(unticked))
        try await syncAll(b, a)
        let atA = try await current(a, i1)
        XCTAssertFalse(atA.done)

        // A move is a `pos` edit: both devices move "bread" offline, the
        // later push wins, and the list has three items either way.
        var movedByA = try await current(a, i3)
        movedByA.pos = 0.5
        try await a.core.editObject(groupId: g, id: i3, body: .todoItem(movedByA))
        var movedByB = try await current(b, i3)
        movedByB.pos = 1.5
        try await b.core.editObject(groupId: g, id: i3, body: .todoItem(movedByB))
        _ = try await a.core.sync()
        _ = try await b.core.sync()
        _ = try await a.core.sync()
        let orderAtA = await ordered(a)
        let orderAtB = await ordered(b)
        XCTAssertEqual(orderAtA, ["milk", "bread", "eggs"])
        XCTAssertEqual(orderAtB, ["milk", "bread", "eggs"])
        let moved = try await current(a, i3)
        XCTAssertEqual(moved.pos, 1.5)
        let three = await self.list(a, g, .todoItem)
        XCTAssertEqual(three.count, 3)

        try await a.core.deleteObject(groupId: g, id: i2)
        try await syncAll(a, b)
        order = await ordered(b)
        XCTAssertEqual(order, ["milk", "bread"])
        try await b.core.deleteObject(groupId: g, id: list)
        try await syncAll(b, a)
        let none = await self.list(a, g, .todoItem)
        let gone = await read(a, g, list)
        XCTAssertEqual(none, [])
        XCTAssertNil(gone)
    }

    func testF26Note() async throws {
        let w = try await pair("Notes")
        let (a, b, g) = (w.a, w.b, w.g)
        let n = try await a.core.createObject(groupId: g, parentId: nil, body: .note(Note(title: "Plan")))
        let wrote = try await a.core.saveNote(groupId: g, noteId: n, text: "milk\n")
        let wroteAgain = try await a.core.saveNote(groupId: g, noteId: n, text: "milk\n")
        XCTAssertTrue(wrote)
        XCTAssertFalse(wroteAgain)
        try await syncAll(a, b)
        var text = try await b.core.readNote(groupId: g, noteId: n)
        XCTAssertEqual(text, "milk\n")
        var updates = await list(b, g, .noteUpdate)
        XCTAssertEqual(updates.map(\.parentId), [n])

        // Offline, different insertions on each device: one text afterwards.
        let fromA = try await a.core.saveNote(groupId: g, noteId: n, text: "milk\neggs\n")
        let fromB = try await b.core.saveNote(groupId: g, noteId: n, text: "bread\nmilk\n")
        XCTAssertTrue(fromA)
        XCTAssertTrue(fromB)
        try await syncAll(a, b)
        try await syncAll(a, b)
        text = try await a.core.readNote(groupId: g, noteId: n)
        XCTAssertEqual(text, "bread\nmilk\neggs\n")
        let textAtB = try await b.core.readNote(groupId: g, noteId: n)
        XCTAssertEqual(textAtB, text)
        updates = await list(a, g, .noteUpdate)
        XCTAssertEqual(updates.count, 3)

        // A title edit is a rebase beside B's update.
        try await a.core.editObject(groupId: g, id: n, body: .note(Note(title: "Plan B")))
        _ = try await b.core.saveNote(groupId: g, noteId: n, text: "bread\nmilk\neggs\nbutter\n")
        try await syncAll(a, b)
        try await syncAll(a, b)
        let retitled = await read(b, g, n)
        XCTAssertEqual(retitled?.body, .note(Note(title: "Plan B")))
        text = try await a.core.readNote(groupId: g, noteId: n)
        XCTAssertEqual(text, "bread\nmilk\neggs\nbutter\n")

        // The note's delete cascades to its updates.
        try await a.core.deleteObject(groupId: g, id: n)
        try await syncAll(a, b)
        let gone = await read(b, g, n)
        XCTAssertNil(gone)
        let updatesAtB = await list(b, g, .noteUpdate)
        let updatesAtA = await list(a, g, .noteUpdate)
        XCTAssertEqual(updatesAtB, [])
        XCTAssertEqual(updatesAtA, [])
    }

    func testF27ExpensePoolExpenseSettlement() async throws {
        let w = try await pair("Expenses")
        let (a, b, g) = (w.a, w.b, w.g)
        let poolId = a.core.generalPoolId(groupId: g)
        XCTAssertEqual(poolId, b.core.generalPoolId(groupId: g))
        XCTAssertEqual(poolId, uuidV5(namespace: g, name: Data("pool".utf8)))
        try await a.core.createObjectWithId(groupId: g, id: poolId, parentId: nil, body: .expensePool(ExpensePool(title: "General", archived: false)))
        let made = await read(a, g, poolId)
        XCTAssertEqual(made?.id, poolId)
        XCTAssertEqual(made?.body, .expensePool(ExpensePool(title: "General", archived: false)))
        try await syncAll(a, b)
        // Created again, the singleton is edited, not replaced.
        try await b.core.createObjectWithId(groupId: g, id: poolId, parentId: nil, body: .expensePool(ExpensePool(title: "Shared", archived: false)))
        let renamed = await read(b, g, poolId)
        XCTAssertEqual(renamed?.author, w.userA)
        XCTAssertEqual(renamed?.pending, true)
        XCTAssertEqual(renamed?.body, .expensePool(ExpensePool(title: "Shared", archived: false)))
        try await syncAll(b, a)
        let pools = await list(a, g, .expensePool)
        XCTAssertEqual(pools.map(\.id), [poolId])
        XCTAssertEqual(pools.first?.body.expensePool?.title, "Shared")

        let date: Int64 = 1_800_000 * 1000
        let equal = [Participant(userId: w.userA, share: 0), Participant(userId: w.userB, share: 0)]
        let dinner = Expense(amount: 3000, currency: "EUR", paidBy: w.userA, participants: equal, split: .equal, kind: .expense, description: "dinner", date: date)
        func expense(_ change: (inout Expense) -> Void) -> ObjectBody {
            var e = dinner
            change(&e)
            return .expense(e)
        }
        let e1 = try await a.core.createObject(groupId: g, parentId: poolId, body: .expense(dinner))
        let e2 = try await a.core.createObject(groupId: g, parentId: poolId, body: expense {
            $0.description = "taxi"
            $0.split = .weights
            $0.participants = [Participant(userId: w.userA, share: 1), Participant(userId: w.userB, share: 2)]
        })
        let exact = [Participant(userId: w.userA, share: 1000), Participant(userId: w.userB, share: 2000)]
        let e3 = try await a.core.createObject(groupId: g, parentId: poolId, body: expense {
            $0.description = "tickets"
            $0.split = .exact
            $0.participants = exact
        })
        let short = await refused { _ = try await a.core.createObject(groupId: g, parentId: poolId, body: expense {
            $0.split = .exact
            $0.participants = [Participant(userId: w.userA, share: 1000), Participant(userId: w.userB, share: 1000)]
        }) }
        XCTAssertEqual(short, "invalid")
        let lowercase = await refused { _ = try await a.core.createObject(groupId: g, parentId: poolId, body: expense { $0.currency = "eur" }) }
        XCTAssertEqual(lowercase, "invalid")
        let poolless = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .expense(dinner)) }
        XCTAssertEqual(poolless, "invalid")
        try await syncAll(a, b)
        var expenses = await list(b, g, .expense)
        XCTAssertEqual(expenses.map(\.parentId), [poolId, poolId, poolId])
        let first = await read(b, g, e1)
        let second = await read(b, g, e2)
        let third = await read(b, g, e3)
        XCTAssertEqual(first?.body, .expense(dinner))
        XCTAssertEqual(second?.body.expense?.split, .weights)
        XCTAssertEqual(third?.body.expense?.participants, exact)

        // Offline, A changes the amount and B adds a participant; both kept.
        try await a.core.editObject(groupId: g, id: e1, body: expense { $0.amount = 3600 })
        try await b.core.editObject(groupId: g, id: e1, body: expense { $0.participants.append(Participant(userId: w.userC, share: 0)) })
        _ = try await a.core.sync()
        let rebased = try await b.core.sync()
        XCTAssertEqual(rebased.invalid, [])
        _ = try await a.core.sync()
        let merged = expense {
            $0.amount = 3600
            $0.participants.append(Participant(userId: w.userC, share: 0))
        }
        let mergedAtA = await read(a, g, e1)
        let mergedAtB = await read(b, g, e1)
        XCTAssertEqual(mergedAtA?.body, merged)
        XCTAssertEqual(mergedAtB?.body, merged)

        // A settlement is append-only: an edit is refused, by its author too;
        // a delete is allowed.
        let paid = Settlement(from: w.userB, to: w.userA, amount: 1500, currency: "EUR", date: date)
        let st = try await b.core.createObject(groupId: g, parentId: poolId, body: .settlement(paid))
        let toSelf = await refused { _ = try await b.core.createObject(groupId: g, parentId: poolId, body: .settlement(Settlement(from: w.userB, to: w.userB, amount: 1500, currency: "EUR", date: date))) }
        XCTAssertEqual(toSelf, "invalid")
        try await syncAll(b, a)
        let settled = await read(a, g, st)
        XCTAssertEqual(settled?.parentId, poolId)
        XCTAssertEqual(settled?.author, w.userB)
        XCTAssertEqual(settled?.body, .settlement(paid))
        let more = ObjectBody.settlement(Settlement(from: w.userB, to: w.userA, amount: 1600, currency: "EUR", date: date))
        let byAuthor = await refused { try await b.core.editObject(groupId: g, id: st, body: more) }
        let byOther = await refused { try await a.core.editObject(groupId: g, id: st, body: more) }
        XCTAssertEqual(byAuthor, "forbidden")
        XCTAssertEqual(byOther, "forbidden")
        let unchanged = await read(b, g, st)
        XCTAssertEqual(unchanged?.body, .settlement(paid))
        try await a.core.deleteObject(groupId: g, id: st)
        try await syncAll(a, b)
        let undone = await read(b, g, st)
        XCTAssertNil(undone)

        // A ticket kind expense splits equally, or is refused.
        let tickets = try await a.core.createObject(groupId: g, parentId: poolId, body: expense {
            $0.description = "concert"
            $0.kind = .ticket
        })
        let weighted = await refused { _ = try await a.core.createObject(groupId: g, parentId: poolId, body: expense {
            $0.kind = .ticket
            $0.split = .weights
            $0.participants = [Participant(userId: w.userA, share: 1), Participant(userId: w.userB, share: 2)]
        }) }
        XCTAssertEqual(weighted, "invalid")
        try await syncAll(a, b)
        let concert = await read(b, g, tickets)
        XCTAssertEqual(concert?.body.expense?.kind, .ticket)
        try await a.core.deleteObject(groupId: g, id: e2)
        try await syncAll(a, b)
        expenses = await list(b, g, .expense)
        XCTAssertEqual(Set(expenses.map(\.id)), [e1, e3, tickets])
    }

    func testF28TicketShare() async throws {
        let w = try await pair("Tickets")
        let (a, b, g) = (w.a, w.b, w.g)
        let poolId = a.core.generalPoolId(groupId: g)
        try await a.core.createObjectWithId(groupId: g, id: poolId, parentId: nil, body: .expensePool(ExpensePool(title: "General", archived: false)))
        let participants = [Participant(userId: w.userA, share: 0), Participant(userId: w.userB, share: 0)]
        let concert = try await a.core.createObject(groupId: g, parentId: poolId, body: .expense(Expense(amount: 9000, currency: "EUR", paidBy: w.userA, participants: participants, split: .equal, kind: .ticket, description: "concert", date: 0)))
        let share = try await a.core.createObject(groupId: g, parentId: concert, body: .ticketShare(TicketShare(holderUserId: w.userA, holderName: "", status: .held, file: nil)))
        let holderless = await refused { _ = try await a.core.createObject(groupId: g, parentId: concert, body: .ticketShare(TicketShare(holderUserId: nil, holderName: "", status: .held, file: nil))) }
        XCTAssertEqual(holderless, "invalid")
        let pdf = Data((0..<300).map { UInt8(($0 * 13) % 256) })
        let file = try await a.core.uploadFile(groupId: g, objectId: share, slot: "file", bytes: pdf)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(share)/file"))
        try await a.core.editObject(groupId: g, id: share, body: .ticketShare(TicketShare(holderUserId: w.userA, holderName: "", status: .held, file: file)))
        try await syncAll(a, b)
        let shareAtB = await read(b, g, share)
        let seen = try XCTUnwrap(shareAtB?.body.ticketShare)
        XCTAssertEqual(seen.holderUserId, w.userA)
        XCTAssertEqual(seen.status, .held)
        XCTAssertEqual(seen.file, file)
        let downloaded = try await b.core.downloadFile(groupId: g, objectId: share, file: try XCTUnwrap(seen.file))
        XCTAssertEqual(downloaded, pdf)
        var shares = await list(b, g, .ticketShare)
        XCTAssertEqual(shares.map(\.parentId), [concert])

        // A transfer edits the holder; the new holder marks it used.
        var offered = seen
        offered.holderUserId = w.userB
        offered.status = .offered
        try await a.core.editObject(groupId: g, id: share, body: .ticketShare(offered))
        try await syncAll(a, b)
        let transferred = await read(b, g, share)
        XCTAssertEqual(transferred?.body, .ticketShare(TicketShare(holderUserId: w.userB, holderName: "", status: .offered, file: file)))
        var used = offered
        used.status = .used
        try await b.core.editObject(groupId: g, id: share, body: .ticketShare(used))
        try await syncAll(b, a)
        let atGate = await read(a, g, share)
        XCTAssertEqual(atGate?.body.ticketShare?.status, .used)
        // A plus-one holds by name.
        let cousin = try await a.core.createObject(groupId: g, parentId: concert, body: .ticketShare(TicketShare(holderUserId: nil, holderName: "Bob's cousin", status: .held, file: nil)))
        try await syncAll(a, b)
        let plusOne = await read(b, g, cousin)
        XCTAssertEqual(plusOne?.body.ticketShare?.holderName, "Bob's cousin")

        try await a.core.deleteObject(groupId: g, id: concert)
        try await syncAll(a, b)
        shares = await list(b, g, .ticketShare)
        XCTAssertEqual(shares, [])
    }

    func testF29Event() async throws {
        let w = try await pair("Calendar")
        let (a, b, g) = (w.a, w.b, w.g)
        let dinner = Event(title: "Dinner", starts: 10 * dayMs, ends: 10 * dayMs + 2 * hourMs, allDay: false, location: "The Pub", geo: nil, yearly: false)
        let ev = try await a.core.createObject(groupId: g, parentId: nil, body: .event(dinner))
        var backwards = dinner
        backwards.ends = dinner.starts - 1
        let crossed = await failure { try await a.core.createObject(groupId: g, parentId: nil, body: .event(backwards)) }
        XCTAssertEqual(crossed, .Invalid(reason: "the event ends before it starts"))
        var offMap = dinner
        offMap.geo = Geo(lat: 91, lng: 0)
        let nowhere = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .event(offMap)) }
        XCTAssertEqual(nowhere, "invalid")
        try await syncAll(a, b)
        var seen = await read(b, g, ev)
        XCTAssertEqual(seen?.body, .event(dinner))
        var events = await list(b, g, .event)
        XCTAssertEqual(events.map(\.id), [ev])

        var later = dinner
        later.ends = dinner.ends + hourMs
        try await b.core.editObject(groupId: g, id: ev, body: .event(later))
        try await syncAll(b, a)
        seen = await read(a, g, ev)
        XCTAssertEqual(seen?.body, .event(later))

        // An edit that crosses start and end is invalid: refused here, never
        // pushed.
        var crossing = later
        crossing.starts = later.ends + 1
        let refusedEdit = await failure { try await a.core.editObject(groupId: g, id: ev, body: .event(crossing)) }
        XCTAssertEqual(refusedEdit, .Invalid(reason: "the event ends before it starts"))
        seen = await read(a, g, ev)
        XCTAssertEqual(seen?.pending, false)
        let report = try await a.core.sync()
        XCTAssertEqual(report.invalid, [])
        _ = try await b.core.sync()
        seen = await read(b, g, ev)
        XCTAssertEqual(seen?.body, .event(later))

        // A yearly all-day event: a birthday of someone not in the app.
        let birthday = Event(title: "Mum", starts: 40 * dayMs, ends: 41 * dayMs, allDay: true, location: "", geo: Geo(lat: 52.37, lng: 4.9), yearly: true)
        let bd = try await a.core.createObject(groupId: g, parentId: nil, body: .event(birthday))
        try await syncAll(a, b)
        seen = await read(b, g, bd)
        XCTAssertEqual(seen?.body, .event(birthday))
        try await b.core.deleteObject(groupId: g, id: ev)
        try await syncAll(b, a)
        events = await list(a, g, .event)
        XCTAssertEqual(events.map(\.id), [bd])
    }

    func testF30PollAndVote() async throws {
        let w = try await pair("Polls")
        let (a, b, g) = (w.a, w.b, w.g)
        func id() -> Uuid { UUID().uuidString.lowercased() }
        let (o1, o2, d1, d2) = (id(), id(), id(), id())
        let choice = Poll(question: "Where?", kind: .choice, options: [PollOption(id: o1, text: "Pub", slot: nil, pos: 1), PollOption(id: o2, text: "Club", slot: nil, pos: 2)], multi: false, closesAt: nil)
        let dates = Poll(question: "When?", kind: .dates, options: [PollOption(id: d1, text: "", slot: 50 * dayMs, pos: 1), PollOption(id: d2, text: "", slot: 51 * dayMs, pos: 2)], multi: true, closesAt: 49 * dayMs)
        let poll = try await a.core.createObject(groupId: g, parentId: nil, body: .poll(choice))
        let datePoll = try await a.core.createObject(groupId: g, parentId: nil, body: .poll(dates))
        var slotless = dates
        slotless.options = [PollOption(id: d1, text: "", slot: nil, pos: 1)]
        let noSlot = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .poll(slotless)) }
        XCTAssertEqual(noSlot, "invalid")
        var optionless = choice
        optionless.options = []
        let noOption = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .poll(optionless)) }
        XCTAssertEqual(noOption, "invalid")
        try await syncAll(a, b)
        let choiceAtB = await read(b, g, poll)
        let datesAtB = await read(b, g, datePoll)
        XCTAssertEqual(choiceAtB?.body, .poll(choice))
        XCTAssertEqual(datesAtB?.body, .poll(dates))
        var polls = await list(b, g, .poll)
        XCTAssertEqual(Set(polls.map(\.id)), [poll, datePoll])

        // B votes: the vote's id is UUIDv5(poll, user); a changed vote is an edit.
        let vote = try await b.core.createObject(groupId: g, parentId: poll, body: .vote(Vote(answers: [Answer(optionId: o1, answer: .yes)])))
        XCTAssertEqual(vote, uuidV5(namespace: poll, name: uuidBytes(w.userB)))
        let twice = await refused { _ = try await b.core.createObject(groupId: g, parentId: datePoll, body: .vote(Vote(answers: [Answer(optionId: d1, answer: .yes), Answer(optionId: d1, answer: .no)]))) }
        XCTAssertEqual(twice, "invalid")
        try await syncAll(b, a)
        var seen = await read(a, g, vote)
        XCTAssertEqual(seen?.parentId, poll)
        XCTAssertEqual(seen?.author, w.userB)
        XCTAssertEqual(seen?.body, .vote(Vote(answers: [Answer(optionId: o1, answer: .yes)])))
        let changed = try await b.core.createObject(groupId: g, parentId: poll, body: .vote(Vote(answers: [Answer(optionId: o2, answer: .yes)])))
        XCTAssertEqual(changed, vote)
        let others = await refused { try await a.core.editObject(groupId: g, id: vote, body: .vote(Vote(answers: []))) }
        XCTAssertEqual(others, "forbidden")
        try await syncAll(b, a)
        seen = await read(a, g, vote)
        XCTAssertEqual(seen?.body.vote?.answers, [Answer(optionId: o2, answer: .yes)])
        var votes = await list(a, g, .vote).filter { $0.parentId == poll }
        XCTAssertEqual(votes.count, 1)
        let voteOfA = try await a.core.createObject(groupId: g, parentId: poll, body: .vote(Vote(answers: [Answer(optionId: o1, answer: .maybe)])))
        XCTAssertEqual(voteOfA, uuidV5(namespace: poll, name: uuidBytes(w.userA)))

        // The author adds an option while B changes its vote offline: both land.
        let o3 = id()
        var grown = choice
        grown.options.append(PollOption(id: o3, text: "Home", slot: nil, pos: 3))
        try await a.core.editObject(groupId: g, id: poll, body: .poll(grown))
        let answers = [Answer(optionId: o1, answer: .no), Answer(optionId: o2, answer: .yes)]
        try await b.core.editObject(groupId: g, id: vote, body: .vote(Vote(answers: answers)))
        try await syncAll(a, b)
        try await syncAll(a, b)
        for phone in [a, b] {
            let thePoll = await read(phone, g, poll)
            let theVote = await read(phone, g, vote)
            XCTAssertEqual(thePoll?.body.poll?.options.map(\.id), [o1, o2, o3])
            XCTAssertEqual(theVote?.body.vote?.answers, answers)
            votes = await list(phone, g, .vote).filter { $0.parentId == poll }
            XCTAssertEqual(votes.count, 2)
        }

        try await a.core.deleteObject(groupId: g, id: poll)
        try await syncAll(a, b)
        let goneVote = await read(b, g, vote)
        let goneVoteOfA = await read(b, g, voteOfA)
        XCTAssertNil(goneVote)
        XCTAssertNil(goneVoteOfA)
        polls = await list(b, g, .poll)
        XCTAssertEqual(polls.map(\.id), [datePoll])
    }

    func testF31Message() async throws {
        let w = try await pair("Chat")
        let (a, b, g) = (w.a, w.b, w.g)
        let m1 = try await a.core.createObject(groupId: g, parentId: nil, body: .message(Message(text: "hi", replyTo: nil)))
        try await syncAll(a, b)
        let m2 = try await b.core.createObject(groupId: g, parentId: m1, body: .message(Message(text: "hi back", replyTo: m1)))
        let ph = try await photo(b, g, m1)
        try await syncAll(b, a)
        let reply = await read(a, g, m2)
        XCTAssertEqual(reply?.parentId, m1)
        XCTAssertEqual(reply?.author, w.userB)
        XCTAssertEqual(reply?.body, .message(Message(text: "hi back", replyTo: m1)))
        let attached = await read(a, g, ph)
        XCTAssertEqual(attached?.parentId, m1)
        var messages = await list(a, g, .message)
        XCTAssertEqual(Set(messages.map(\.id)), [m1, m2])
        let root = await read(a, g, m1)
        XCTAssertNil(root?.parentId)
        XCTAssertNil(root?.body.message?.replyTo)

        try await a.core.editObject(groupId: g, id: m1, body: .message(Message(text: "hi, everyone", replyTo: nil)))
        try await syncAll(a, b)
        let edited = await read(b, g, m1)
        XCTAssertEqual(edited?.author, w.userA)
        XCTAssertEqual(edited?.body, .message(Message(text: "hi, everyone", replyTo: nil)))

        try await b.core.deleteObject(groupId: g, id: m2)
        try await syncAll(b, a)
        let goneReply = await read(a, g, m2)
        let keptPhoto = await read(a, g, ph)
        XCTAssertNil(goneReply)
        XCTAssertNotNil(keptPhoto)
        try await a.core.deleteObject(groupId: g, id: m1)
        try await syncAll(a, b)
        let gonePhoto = await read(b, g, ph)
        XCTAssertNil(gonePhoto)
        messages = await list(b, g, .message)
        XCTAssertEqual(messages, [])
    }

    func testF32Venue() async throws {
        let w = try await pair("Venues")
        let (a, b, g) = (w.a, w.b, w.g)
        let pub = Venue(name: "The Pub", category: .pub, address: "1 High Street", geo: Geo(lat: 52.37, lng: 4.9), url: "https://pub.example", notes: "quiet on Mondays")
        let v = try await a.core.createObject(groupId: g, parentId: nil, body: .venue(pub))
        var nameless = pub
        nameless.name = ""
        let noName = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .venue(nameless)) }
        XCTAssertEqual(noName, "invalid")
        try await syncAll(a, b)
        var seen = await read(b, g, v)
        XCTAssertEqual(seen?.body, .venue(pub))
        let venues = await list(b, g, .venue)
        XCTAssertEqual(venues.map(\.id), [v])
        let c = try await b.core.createObject(groupId: g, parentId: v, body: .comment(Comment(text: "good beer")))
        let r = try await b.core.createObject(groupId: g, parentId: v, body: .reaction(Reaction(emoji: "🍺")))
        XCTAssertEqual(r, uuidV5(namespace: v, name: uuidBytes(w.userB)))
        try await syncAll(b, a)
        let commentAtA = await read(a, g, c)
        let reactionAtA = await read(a, g, r)
        XCTAssertEqual(commentAtA?.parentId, v)
        XCTAssertEqual(reactionAtA?.parentId, v)

        var louder = pub
        louder.notes = "quiet on Mondays, loud on Fridays"
        louder.category = .bar
        try await a.core.editObject(groupId: g, id: v, body: .venue(louder))
        try await syncAll(a, b)
        seen = await read(b, g, v)
        XCTAssertEqual(seen?.body, .venue(louder))
        XCTAssertEqual(seen?.body.venue?.geo, pub.geo)

        try await a.core.deleteObject(groupId: g, id: v)
        try await syncAll(a, b)
        for id in [v, c, r] {
            let gone = await read(b, g, id)
            XCTAssertNil(gone)
        }
    }

    func testF33MemberProfile() async throws {
        let w = try await pair("Profiles")
        let (a, b, g) = (w.a, w.b, w.g)
        let mine = a.core.memberProfileId(groupId: g, userId: w.userA)
        XCTAssertEqual(mine, b.core.memberProfileId(groupId: g, userId: w.userA))
        XCTAssertEqual(mine, uuidV5(namespace: g, name: uuidBytes(w.userA)))
        let anna = MemberProfile(displayName: "Anna", avatar: Data([9, 9, 9]), birthday: Birthday(month: 5, day: 17, year: nil))
        let made = try await a.core.createObject(groupId: g, parentId: nil, body: .memberProfile(anna))
        XCTAssertEqual(made, mine)
        var thirteenth = anna
        thirteenth.birthday = Birthday(month: 13, day: 1, year: nil)
        let noDate = await refused { _ = try await a.core.createObject(groupId: g, parentId: nil, body: .memberProfile(thirteenth)) }
        XCTAssertEqual(noDate, "invalid")
        let bob = MemberProfile(displayName: "Bob", avatar: Data(), birthday: nil)
        let bobs = try await b.core.createObject(groupId: g, parentId: nil, body: .memberProfile(bob))
        XCTAssertEqual(bobs, a.core.memberProfileId(groupId: g, userId: w.userB))
        try await syncAll(a, b)
        try await syncAll(a, b)
        var annaAtB = await read(b, g, mine)
        XCTAssertEqual(annaAtB?.body, .memberProfile(anna))
        let bobAtA = await read(a, g, bobs)
        XCTAssertEqual(bobAtA?.author, w.userB)
        XCTAssertEqual(bobAtA?.body, .memberProfile(bob))
        let profiles = await list(a, g, .memberProfile)
        XCTAssertEqual(Set(profiles.map(\.id)), [mine, bobs])

        // Its user edits it; the other device sees the edit.
        var withYear = anna
        withYear.birthday = Birthday(month: 5, day: 17, year: 1990)
        try await a.core.editObject(groupId: g, id: mine, body: .memberProfile(withYear))
        try await syncAll(a, b)
        annaAtB = await read(b, g, mine)
        let annaAtA = await read(a, g, mine)
        XCTAssertEqual(annaAtB?.body, .memberProfile(withYear))
        XCTAssertEqual(annaAtA?.body, .memberProfile(withYear))
        // Another member's edit is refused with `forbidden`.
        var renamed = withYear
        renamed.displayName = "Not Anna"
        let others = await refused { try await b.core.editObject(groupId: g, id: mine, body: .memberProfile(renamed)) }
        XCTAssertEqual(others, "forbidden")
        try await syncAll(b, a)
        let still = await read(a, g, mine)
        XCTAssertEqual(still?.body, .memberProfile(withYear))

        try await b.core.deleteObject(groupId: g, id: bobs)
        try await syncAll(b, a)
        let gone = await read(a, g, bobs)
        XCTAssertNil(gone)
    }

    func testF34InviteSecret() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Invites")
        var secrets = await list(a, g, .inviteSecret)
        XCTAssertEqual(secrets, [])
        let link = try await invite(a, g)
        secrets = await list(a, g, .inviteSecret)
        XCTAssertEqual(secrets.count, 1)
        let secret = try XCTUnwrap(secrets.first?.body.inviteSecret)
        XCTAssertNotNil(secret.inviteId.range(of: "^[0-9a-f-]{36}$", options: .regularExpression))
        XCTAssertEqual(secret.secret.count, 16)
        XCTAssertEqual(secrets[0].author, userA)
        XCTAssertEqual(secrets[0].pending, false)
        XCTAssertNil(secrets[0].parentId)
        // Every holder reads it, so any of them can verify a joiner; the
        // joiner itself is verified through it.
        _ = try await b.core.join(link: link)
        let pending = try await a.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(pending.first?.inviteVerified, true)
        try await a.core.approveKeyRequest(requestId: try XCTUnwrap(pending.first).requestId)
        _ = try await b.core.sync()
        let atB = await read(b, g, secrets[0].id)
        XCTAssertEqual(atB?.author, userA)
        XCTAssertEqual(atB?.body, .inviteSecret(secret))
        // Append-only: an edit is refused, the author's too.
        let byAuthor = await refused { try await a.core.editObject(groupId: g, id: secrets[0].id, body: .inviteSecret(secret)) }
        let byOther = await refused { try await b.core.editObject(groupId: g, id: secrets[0].id, body: .inviteSecret(secret)) }
        XCTAssertEqual(byAuthor, "forbidden")
        XCTAssertEqual(byOther, "forbidden")
        let untouched = await read(a, g, secrets[0].id)
        XCTAssertEqual(untouched?.pending, false)
        // Its delete, like any object's, is seen by the other device.
        try await a.core.deleteObject(groupId: g, id: secrets[0].id)
        try await syncAll(a, b)
        let none = await list(b, g, .inviteSecret)
        XCTAssertEqual(none, [])
    }

    func testF35UnknownField() throws {
        throw XCTSkip("F35 is skipped by the document's own rule: the core's conformance vectors cover it, and the in-memory server cannot hand out an object at a newer schema version yet (03-testing.md).")
    }
}
