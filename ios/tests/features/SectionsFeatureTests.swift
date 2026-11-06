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
        XCTAssertEqual(screen.sections.map(\.title), ["Timeline", "Chat", "Photos", "Lists", "Notes", "Calendar", "Polls", "Money", "Map"])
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
        // A viewer opens the same sections and is offered no write in any
        // of them: no form, no edit, no delete, their own things included.
        let (_, userV, _) = world.users()
        let v = try await world.phone(userV)
        try await addMember(a, v, g, role: "viewer")
        let modelV = await appModel(v)
        let viewer = GroupScreenModel(context: modelV.context(for: g))
        XCTAssertEqual(viewer.context.role, "viewer")
        XCTAssertFalse(viewer.context.canWrite)
        XCTAssertEqual(viewer.sections, GroupSection.allCases)
        for section in viewer.sections {
            await viewer.open(section)
            XCTAssertFalse(viewer.model(for: section).context.canWrite, section.title)
        }
        XCTAssertEqual(viewer.timeline.posts.map(viewer.timeline.canChange), [false])
        XCTAssertEqual(viewer.chat.messages.map(viewer.chat.canChange), [false])
        XCTAssertEqual(viewer.money.pools.map(viewer.money.canEdit), [false])
        XCTAssertFalse(MembersModel(context: modelV.context(for: g)).canEditProfile(of: userV))
        XCTAssertFalse(InviteModel(context: modelV.context(for: g), origin: World.origin).canInvite)
        // The core's refusal is the backstop, not the screen.
        do {
            _ = try await viewer.timeline.post("a viewer's post")
            XCTFail("a viewer wrote")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "forbidden")
        }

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

        // Without a network the post and its photo are written all the
        // same (F55): both wait in the outbox, the phone shows the photo
        // from its own copy, and the next sync uploads the file before the
        // photo that names it.
        world.server.setOffline(offline: true)
        let onTheTrain = image(9)
        let later = try await timelineB.post("On the train", photos: [onTheTrain])
        XCTAssertNil(timelineB.lastError)
        XCTAssertEqual(timelineB.posts.first?.id, later)
        XCTAssertEqual(timelineB.posts.first?.pending, true)
        let waiting = try XCTUnwrap(timelineB.photos(of: later).first)
        XCTAssertEqual(waiting.pending, true)
        XCTAssertFalse(world.server.hasBlob(key: "g/\(g)/o/\(waiting.id)/full"))
        let ownCopy = try await timelineB.fullImage(of: waiting.id)
        XCTAssertEqual(ownCopy, onTheTrain.full)
        world.server.setOffline(offline: false)
        await timelineB.settle()
        XCTAssertEqual(timelineB.posts.first?.pending, false)
        XCTAssertEqual(timelineB.photos(of: later).first?.pending, false)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(waiting.id)/full"))
        await timelineA.settle()
        let arrived = try XCTUnwrap(timelineA.photos(of: later).first)
        let downloaded = try await timelineA.fullImage(of: arrived.id)
        XCTAssertEqual(downloaded, onTheTrain.full)
        // The file's reference says what it is called and what kind it is.
        XCTAssertEqual(arrived.body.photo?.full?.name, "photo.jpg")
        XCTAssertEqual(arrived.body.photo?.full?.mediaType, "image/jpeg")
    }

    func testF67Chat() async throws {
        let (a, b, g) = try await pair("Chat")
        let chatA = ChatModel(context: context(a, g))
        let chatB = ChatModel(context: context(b, g))
        func texts(_ chat: ChatModel) -> [String] { chat.messages.map(ChatModel.text(of:)) }

        // Messages oldest first, on both phones.
        let m1 = try await chatA.send("Anyone up for dinner on Friday? I can book the place on the corner if we are six or fewer, otherwise we need the back room.")
        await chatB.settle()
        let m2 = try await chatB.send("second")
        await chatA.settle()
        let m3 = try await chatA.send("third")
        XCTAssertEqual(chatA.messages.map(\.id), [m1, m2, m3])
        await chatB.settle()
        XCTAssertEqual(chatB.messages.map(\.id), [m1, m2, m3])

        // A reply shows its parent's excerpt: the start of what it answers.
        let reply = try await chatB.send("count me in", replyTo: m1)
        XCTAssertEqual(chatB.messages.map(\.id), [m1, m2, m3, reply])
        let shown = try XCTUnwrap(chatB.messages.last)
        XCTAssertTrue(chatB.isReply(shown))
        XCTAssertEqual(chatB.repliedTo(shown)?.id, m1)
        let excerpt = try XCTUnwrap(chatB.replyExcerpt(of: shown))
        XCTAssertEqual(excerpt, String(ChatModel.text(of: chatB.messages[0]).prefix(ChatModel.excerptLength)) + "…")
        XCTAssertEqual(excerpt.count, ChatModel.excerptLength + 1)
        XCTAssertEqual(shown.parentId, m1, "a reply hangs under its thread's first message")
        XCTAssertNil(chatB.replyExcerpt(of: chatB.messages[1]), "a message that answers nothing quotes nothing")
        XCTAssertFalse(chatB.isReply(chatB.messages[1]))
        await chatA.settle()
        XCTAssertEqual(chatA.replyExcerpt(of: try XCTUnwrap(chatA.messages.last)), excerpt)
        // A reply to a reply stays in the same thread and quotes the reply.
        let nested = try await chatA.send("six then", replyTo: reply)
        let last = try XCTUnwrap(chatA.messages.last)
        XCTAssertEqual(last.id, nested)
        XCTAssertEqual(last.parentId, m1)
        XCTAssertEqual(chatA.replyExcerpt(of: last), "count me in")

        // The replies hang under the thread's first message: deleting it
        // deletes them, which the screen says before it does.
        XCTAssertEqual(chatA.replies(under: chatA.messages[0]).map(\.id), [reply, nested])
        XCTAssertEqual(chatA.replies(under: chatA.messages[1]), [])

        // Edit and delete on own messages only.
        XCTAssertEqual(chatA.messages.map(chatA.canChange), [true, false, true, false, true])
        await chatB.settle()
        XCTAssertEqual(chatB.messages.map(chatB.canChange), [false, true, false, true, false])
        try await chatB.edit(reply, text: "count me in, plus one")
        XCTAssertEqual(chatB.repliedTo(try XCTUnwrap(chatB.messages.first { $0.id == reply }))?.id, m1, "an edit keeps what the message answers")
        await chatA.settle()
        XCTAssertEqual(texts(chatA)[3], "count me in, plus one")
        XCTAssertGreaterThan(chatA.messages[3].editedAtMs, chatA.messages[3].authoredAtMs)
        do {
            try await chatA.edit(m2, text: "A's words")
            XCTFail("another member's message was edited")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "forbidden")
        }
        XCTAssertEqual(texts(chatA)[1], "second")

        // A picture goes with a message, as its child.
        let picture = image(3)
        let withPhoto = try await chatA.send("the menu", photos: [picture])
        await chatB.settle()
        XCTAssertEqual(chatB.photos(of: withPhoto).map { $0.body.photo?.thumbnail }, [picture.thumbnail])

        // Deleting one's own; a reply whose parent is gone quotes nothing.
        try await chatA.delete(m3)
        XCTAssertEqual(chatA.messages.map(\.id), [m1, m2, reply, nested, withPhoto])
        try await chatB.delete(reply)
        await chatA.settle()
        let orphan = try XCTUnwrap(chatA.messages.first { $0.id == nested })
        XCTAssertTrue(chatA.isReply(orphan))
        XCTAssertNil(chatA.replyExcerpt(of: orphan))
        await chatB.settle()
        XCTAssertEqual(chatB.messages.map(\.id), [m1, m2, nested, withPhoto])
    }

    func testF68Photos() async throws {
        let (a, b, g) = try await pair("Albums")
        let photosA = PhotosModel(context: context(a, g))
        let photosB = PhotosModel(context: context(b, g))

        // Albums with their covers: a new album names none.
        let summer = try await photosA.createAlbum(title: "Summer")
        a.clock.advance(ms: 1_000)
        let winter = try await photosA.createAlbum(title: "Winter")
        XCTAssertEqual(photosA.albums.map(PhotosModel.title(of:)), ["Winter", "Summer"], "newest first")
        XCTAssertEqual(photosA.albums.map { photosA.cover(of: $0)?.id }, [nil, nil])
        await photosB.settle()
        XCTAssertEqual(photosB.albums.map(\.id), [winter, summer])

        // A photo added to an album shows in it, on both phones.
        let beach = try await photosB.addPhoto(image(1), to: summer, caption: "beach")
        let hills = try await photosB.addPhoto(image(2), to: summer, caption: "hills")
        XCTAssertEqual(photosB.photos(in: summer).map(\.id), [beach, hills])
        XCTAssertEqual(photosB.photos(in: winter), [])
        await photosA.settle()
        XCTAssertEqual(photosA.photos(in: summer).map { $0.body.photo?.caption }, ["beach", "hills"])
        XCTAssertEqual(photosA.photos(in: summer).map { $0.body.photo?.thumbnail }, [image(1).thumbnail, image(2).thumbnail])
        let full = try await photosA.fullImage(of: hills)
        XCTAssertEqual(full, image(2).full)
        XCTAssertEqual(photosA.cover(of: try XCTUnwrap(photosA.albums.last))?.id, nil, "photos alone make no cover")

        // Setting the cover changes the album's tile, for everyone.
        try await photosA.setCover(of: summer, to: hills)
        let tileA = try XCTUnwrap(photosA.albums.first { $0.id == summer })
        XCTAssertEqual(photosA.cover(of: tileA)?.id, hills)
        XCTAssertEqual(photosA.cover(of: tileA)?.body.photo?.thumbnail, image(2).thumbnail)
        await photosB.settle()
        let tileB = try XCTUnwrap(photosB.albums.first { $0.id == summer })
        XCTAssertEqual(photosB.cover(of: tileB)?.id, hills)
        // Another member changes it, and renames the album: both hold.
        try await photosB.setCover(of: summer, to: beach)
        try await photosB.rename(summer, title: "Summer 2026")
        await photosA.settle()
        let renamed = try XCTUnwrap(photosA.albums.first { $0.id == summer })
        XCTAssertEqual(PhotosModel.title(of: renamed), "Summer 2026")
        XCTAssertEqual(photosA.cover(of: renamed)?.id, beach)

        // A photo full size has its caption, comments and reactions.
        try await photosA.setCaption(beach, caption: "the beach at six")
        _ = try await photosA.comment(on: beach, text: "cold water")
        _ = try await photosA.react(to: beach, emoji: "😂")
        await photosB.settle()
        XCTAssertEqual(photosB.snapshot[beach]?.body.photo?.caption, "the beach at six")
        XCTAssertEqual(photosB.snapshot[beach]?.body.photo?.thumbnail, image(1).thumbnail, "the caption is the photo's one editable part")
        XCTAssertEqual(photosB.comments(of: beach).map { $0.body.comment?.text }, ["cold water"])
        XCTAssertEqual(photosB.reactions(of: beach).map { $0.body.reaction?.emoji }, ["😂"])

        // A cover that is deleted leaves the tile without one; an album's
        // delete takes its photos.
        try await photosB.delete(beach)
        await photosA.settle()
        XCTAssertNil(photosA.cover(of: try XCTUnwrap(photosA.albums.first { $0.id == summer })))
        XCTAssertEqual(photosA.photos(in: summer).map(\.id), [hills])
        XCTAssertFalse(world.server.hasBlob(key: "g/\(g)/o/\(beach)/full"))
        try await photosA.delete(summer)
        await photosB.settle()
        XCTAssertEqual(photosB.albums.map(\.id), [winter])
        XCTAssertEqual(photosB.snapshot.all(.photo), [])
    }

    func testF69Lists() async throws {
        let (a, b, g) = try await pair("Lists")
        let listsA = ListsModel(context: context(a, g))
        let listsB = ListsModel(context: context(b, g))
        func texts(_ lists: ListsModel, _ list: Uuid) -> [String] { lists.items(of: list).compactMap { $0.body.todoItem?.text } }
        func done(_ lists: ListsModel, _ list: Uuid) -> [Bool] { lists.items(of: list).compactMap { $0.body.todoItem?.done } }

        let shopping = try await listsA.createList(title: "Shopping")
        let milk = try await listsA.addItem(to: shopping, text: "milk")
        let eggs = try await listsA.addItem(to: shopping, text: "eggs")
        let bread = try await listsA.addItem(to: shopping, text: "bread", assignee: b.userId, due: 20 * dayMs)
        XCTAssertEqual(listsA.lists.map(ListsModel.title(of:)), ["Shopping"])
        // The items in `pos` order: each new one goes to the end.
        XCTAssertEqual(texts(listsA, shopping), ["milk", "eggs", "bread"])
        XCTAssertEqual(listsA.items(of: shopping).compactMap { $0.body.todoItem?.pos }, [1, 2, 3])
        await listsB.settle()
        XCTAssertEqual(texts(listsB, shopping), ["milk", "eggs", "bread"])
        let forB = try XCTUnwrap(listsB.snapshot[bread]?.body.todoItem)
        XCTAssertEqual(forB.assignee, b.userId)
        XCTAssertEqual(forB.due, 20 * dayMs)

        // A due date is a day: its midnight in UTC, wherever the person is.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        listsA.calendar = tokyo
        let lateOnTheFourth = try XCTUnwrap(tokyo.date(from: DateComponents(year: 2027, month: 3, day: 4, hour: 23, minute: 30)))
        XCTAssertEqual(listsA.dueDay(lateOnTheFourth), Int64(try XCTUnwrap(Days.utc.date(from: DateComponents(year: 2027, month: 3, day: 4))).timeIntervalSince1970 * 1000))
        XCTAssertEqual(listsA.dueDay(lateOnTheFourth) % dayMs, 0)
        XCTAssertEqual(Days.localDate(ofUtcDay: listsA.dueDay(lateOnTheFourth), in: tokyo), tokyo.startOfDay(for: lateOnTheFourth))

        // A tick toggles, and the other phone sees it; again unticks.
        try await listsB.toggle(eggs)
        XCTAssertEqual(done(listsB, shopping), [false, true, false])
        await listsA.settle()
        XCTAssertEqual(done(listsA, shopping), [false, true, false])
        try await listsA.toggle(eggs)
        await listsB.settle()
        XCTAssertEqual(done(listsB, shopping), [false, false, false])

        // A reorder holds after a sync: bread to the top, on both phones.
        try await listsA.move(bread, to: 0)
        XCTAssertEqual(texts(listsA, shopping), ["bread", "milk", "eggs"])
        await listsB.settle()
        XCTAssertEqual(texts(listsB, shopping), ["bread", "milk", "eggs"])
        // Between two others, and to the end; never a duplicate.
        try await listsB.move(bread, to: 1)
        XCTAssertEqual(texts(listsB, shopping), ["milk", "bread", "eggs"])
        try await listsB.move(milk, to: 2)
        XCTAssertEqual(texts(listsB, shopping), ["bread", "eggs", "milk"])
        await listsA.settle()
        XCTAssertEqual(texts(listsA, shopping), ["bread", "eggs", "milk"])
        XCTAssertEqual(listsA.snapshot.all(.todoItem).count, 3)
        // A move changes the place and nothing else of the item.
        let moved = try XCTUnwrap(listsA.snapshot[bread]?.body.todoItem)
        XCTAssertEqual(moved.assignee, b.userId)
        XCTAssertEqual(moved.due, 20 * dayMs)

        // Text, assignee and due are edited together; the place stays.
        try await listsA.update(eggs, text: "a dozen eggs", assignee: a.userId, due: nil)
        await listsB.settle()
        XCTAssertEqual(texts(listsB, shopping), ["bread", "a dozen eggs", "milk"])
        XCTAssertEqual(listsB.snapshot[eggs]?.body.todoItem?.assignee, a.userId)
        // The members a todo can be for are the group's.
        await listsA.loadMembers()
        XCTAssertEqual(listsA.members.map(\.userId), [a.userId, b.userId])

        // An item is deleted; a list's delete takes its items.
        try await listsB.delete(milk)
        await listsA.settle()
        XCTAssertEqual(texts(listsA, shopping), ["bread", "a dozen eggs"])
        try await listsA.rename(shopping, title: "Groceries")
        try await listsA.delete(shopping)
        await listsB.settle()
        XCTAssertEqual(listsB.lists, [])
        XCTAssertEqual(listsB.snapshot.all(.todoItem), [])
    }

    func testF80Notes() async throws {
        let (a, b, g) = try await pair("Notes")
        let notesA = NotesModel(context: context(a, g))
        let notesB = NotesModel(context: context(b, g))

        // The notes by title, whatever order they were made in.
        let plan = try await notesA.createNote(title: "plan for Saturday")
        _ = try await notesA.createNote(title: "Zoo tickets")
        _ = try await notesB.createNote(title: "Addresses")
        await notesA.settle()
        await notesB.settle()
        XCTAssertEqual(notesA.notes.map(NotesModel.title(of:)), ["Addresses", "plan for Saturday", "Zoo tickets"])
        XCTAssertEqual(notesB.notes.map(\.id), notesA.notes.map(\.id))

        // The editor: what one phone saves the other opens.
        let editorA = notesA.editor(for: plan)
        await editorA.open()
        XCTAssertEqual(editorA.text, "")
        XCTAssertFalse(editorA.isDirty)
        editorA.text = "milk\n"
        XCTAssertTrue(editorA.isDirty)
        try await editorA.save()
        XCTAssertFalse(editorA.isDirty)
        await notesB.settle()
        let editorB = notesB.editor(for: plan)
        await editorB.open()
        XCTAssertEqual(editorB.text, "milk\n")

        // An edit saved on one device and another on a second merge after
        // both sync: B has not seen A's when it saves its own.
        editorA.text = "milk\neggs\n"
        try await editorA.save()
        editorB.text = "bread\nmilk\n"
        try await editorB.save()
        XCTAssertEqual(editorB.text, "bread\nmilk\neggs\n", "B's save pulled A's update: the editor shows both")
        XCTAssertFalse(editorB.isDirty)
        await notesA.settle()
        await editorA.refresh()
        XCTAssertEqual(editorA.text, "bread\nmilk\neggs\n")
        XCTAssertFalse(editorA.isDirty)
        let stored = try await a.core.readNote(groupId: g, noteId: plan)
        XCTAssertEqual(stored, "bread\nmilk\neggs\n")

        // Nothing changed, nothing written.
        let updates = try await a.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: plan).count
        let wrote = try await editorA.commit()
        XCTAssertFalse(wrote)
        let updatesAfter = try await a.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: plan).count
        XCTAssertEqual(updatesAfter, updates)

        // Typed during a sync (F38): the app syncs under an open editor,
        // with no save before it, and pulls a line another phone wrote.
        // The editor's save goes through its session, so both are kept
        // and the screen shows the merged note: nothing is replaced.
        let model = await appModel(a)
        let open = NotesModel(context: model.context(for: g)).editor(for: plan)
        await open.open()
        XCTAssertTrue(open.isOpen)
        open.text = "bread\nmilk\neggs\nbutter\n"
        editorB.text = "tea\nbread\nmilk\neggs\n"
        try await editorB.save()
        await model.sync()
        let held = try await a.core.readNote(groupId: g, noteId: plan)
        XCTAssertEqual(held, "tea\nbread\nmilk\neggs\n", "the sync pulled B's line under the open editor, and saved nothing of A's")
        XCTAssertEqual(open.text, "bread\nmilk\neggs\nbutter\n")
        // The screen refreshes its editor after every sync: the person's
        // unsaved line and B's are both there.
        await open.refresh()
        XCTAssertEqual(open.text, "tea\nbread\nmilk\neggs\nbutter\n")
        XCTAssertFalse(open.isDirty)
        await model.sync()
        await notesB.settle()
        await editorB.refresh()
        XCTAssertEqual(editorB.text, "tea\nbread\nmilk\neggs\nbutter\n")

        // Going on from the answered session adds only what was typed
        // since, and a refresh with nothing typed writes nothing.
        let before = try await a.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: plan).count
        await open.refresh()
        open.text += "jam\n"
        let wroteOne = try await open.commit()
        XCTAssertTrue(wroteOne)
        await open.refresh()
        let after = try await a.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: plan).count
        XCTAssertEqual(after, before + 1)
        XCTAssertEqual(open.text, "tea\nbread\nmilk\neggs\nbutter\njam\n")

        // Two editors that both typed without a network merge when both
        // are back, each keeping its own line.
        await model.sync()
        await notesB.settle()
        await editorB.refresh()
        XCTAssertEqual(editorB.text, open.text)
        world.server.setOffline(offline: true)
        open.text = "FIRST\n" + open.text
        editorB.text += "last\n"
        try await open.save()
        try await editorB.save()
        world.server.setOffline(offline: false)
        await model.sync()
        await notesB.settle()
        await model.sync()
        await open.refresh()
        await editorB.refresh()
        XCTAssertEqual(open.text, "FIRST\ntea\nbread\nmilk\neggs\nbutter\njam\nlast\n")
        XCTAssertEqual(editorB.text, open.text)

        // A viewer's editor shows what a sync brought and saves nothing.
        let (userV, _, _) = world.users()
        let v = try await world.phone(userV)
        try await addMember(a, v, g, role: "viewer")
        _ = try await v.core.sync()
        let reader = NotesModel(context: context(v, g, role: "viewer")).editor(for: plan)
        await reader.open()
        XCTAssertEqual(reader.text, open.text)
        open.text += "for everyone\n"
        try await open.save()
        _ = try await v.core.sync()
        await reader.refresh()
        XCTAssertEqual(reader.text, open.text)
        reader.text = "a viewer's words"
        let refused = await failure { try await reader.commit() }
        XCTAssertEqual(refused?.kind, "forbidden")

        // A closed editor holds no session; closing twice is nothing.
        await open.close()
        await open.close()
        XCTAssertFalse(open.isOpen)

        // A title is renamed beside the body; a deleted note leaves the list.
        try await notesB.rename(plan, title: "Plan B")
        await notesA.settle()
        XCTAssertEqual(notesA.notes.map(NotesModel.title(of:)), ["Addresses", "Plan B", "Zoo tickets"])
        try await notesA.delete(plan)
        await notesB.settle()
        XCTAssertEqual(notesB.notes.map(NotesModel.title(of:)), ["Addresses", "Zoo tickets"])
        let orphans = try await b.core.listObjectsOf(groupId: g, objectTypes: ["NoteUpdate"], parentId: plan)
        XCTAssertEqual(orphans, [])
    }

    func testF81Calendar() async throws {
        let (a, b, g) = try await pair("Calendar")
        // The person's days are days of Amsterdam, whatever the test machine is set to.
        var amsterdam = Calendar(identifier: .gregorian)
        amsterdam.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        let calendarA = CalendarModel(context: context(a, g))
        let calendarB = CalendarModel(context: context(b, g))
        calendarA.calendar = amsterdam
        calendarB.calendar = amsterdam
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try XCTUnwrap(amsterdam.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute)))
        }
        func titles(_ calendar: CalendarModel) -> [[String]] {
            calendar.days.map { $0.entries.map(\.title) }
        }
        // The month shown is March 2027.
        await calendarA.show(month: try at(1, 12))
        await calendarB.show(month: try at(1, 12))

        // Events by date: the days in order, a day's events by their start,
        // whatever order they were made in.
        let dinner = try await calendarA.create(EventDraft(title: "Dinner", starts: try at(12, 19), ends: try at(12, 21, 30), location: "The Pub"))
        _ = try await calendarA.create(EventDraft(title: "Brunch", starts: try at(12, 11), ends: try at(12, 12)))
        _ = try await calendarA.create(EventDraft(title: "Market", starts: try at(6, 9), ends: try at(6, 10)))
        let trip = try await calendarA.create(EventDraft(title: "Trip", starts: try at(12, 0), ends: try at(14, 0), allDay: true))
        _ = try await calendarA.create(EventDraft(title: "Late show", starts: try at(20, 23, 30), ends: try at(21, 1)))
        XCTAssertEqual(calendarA.days.map(\.name), ["2027-03-06", "2027-03-12", "2027-03-20"])
        XCTAssertEqual(titles(calendarA), [["Market"], ["Trip", "Brunch", "Dinner"], ["Late show"]])
        await calendarB.settle()
        XCTAssertEqual(titles(calendarB), titles(calendarA))

        // What was written is the core's event: moments for a timed one,
        // whole UTC days for an all-day one, its end the midnight after.
        let stored = try XCTUnwrap(calendarB.snapshot[dinner]?.body.event)
        XCTAssertEqual(stored, Event(title: "Dinner", starts: Int64(try at(12, 19).timeIntervalSince1970 * 1000), ends: Int64(try at(12, 21, 30).timeIntervalSince1970 * 1000), allDay: false, location: "The Pub", geo: nil, yearly: false))
        let days = try XCTUnwrap(calendarB.snapshot[trip]?.body.event)
        XCTAssertTrue(days.allDay)
        XCTAssertEqual(days.starts % dayMs, 0)
        XCTAssertEqual(days.ends - days.starts, 3 * dayMs)
        // And the form reads it back as the person's days.
        let reopened = calendarB.draft(of: days)
        XCTAssertEqual(amsterdam.dateComponents([.month, .day], from: reopened.starts), DateComponents(month: 3, day: 12))
        XCTAssertEqual(amsterdam.dateComponents([.month, .day], from: reopened.ends), DateComponents(month: 3, day: 14))

        // A form whose end is before its start is refused before anything
        // is written: nothing in the list, nothing in the outbox.
        let before = await a.core.listObjects(groupId: g)
        let backwards = EventDraft(title: "Backwards", starts: try at(15, 18), ends: try at(15, 17))
        XCTAssertEqual(backwards.problem(calendar: amsterdam), "An event cannot end before it starts.")
        do {
            _ = try await calendarA.create(backwards)
            XCTFail("an event that ends before it starts was written")
        } catch {
            XCTAssertEqual(error as? FormProblem, FormProblem("An event cannot end before it starts."))
        }
        XCTAssertEqual(calendarA.lastError, "An event cannot end before it starts.")
        let after = await a.core.listObjects(groupId: g)
        XCTAssertEqual(after, before)
        XCTAssertTrue(after.allSatisfy { !$0.pending })
        XCTAssertEqual(titles(calendarA).joined().count, 5)
        // The same for whole days, for an edit, and for a form with no title.
        XCTAssertNotNil(EventDraft(title: "Days", starts: try at(15, 0), ends: try at(14, 0), allDay: true).problem(calendar: amsterdam))
        XCTAssertNil(EventDraft(title: "One day", starts: try at(15, 18), ends: try at(15, 9), allDay: true).problem(calendar: amsterdam), "a day ends on the day it starts")
        XCTAssertEqual(EventDraft(title: " ", starts: try at(15, 9), ends: try at(15, 10)).problem(calendar: amsterdam), "An event needs a title.")
        var crossing = calendarA.draft(of: stored)
        crossing.starts = try at(13, 8)
        do {
            try await calendarA.update(dinner, crossing)
            XCTFail("an edit that crosses start and end was written")
        } catch {
            XCTAssertTrue(error is FormProblem)
        }
        XCTAssertEqual(calendarA.snapshot[dinner]?.body.event, stored)
        XCTAssertEqual(calendarA.snapshot[dinner]?.pending, false)

        // An edit through the form moves the event to its new day, on both phones.
        var moved = calendarA.draft(of: stored)
        moved.starts = try at(20, 19)
        moved.ends = try at(20, 22)
        moved.title = "Dinner, moved"
        try await calendarA.update(dinner, moved)
        XCTAssertNil(calendarA.lastError)
        XCTAssertEqual(titles(calendarA), [["Market"], ["Trip", "Brunch"], ["Dinner, moved", "Late show"]])
        await calendarB.settle()
        XCTAssertEqual(titles(calendarB), titles(calendarA))
        XCTAssertEqual(calendarB.snapshot[dinner]?.body.event?.location, "The Pub")

        // A yearly event is on its day in the month shown, and on the same
        // day a year on: its years are the core's to derive (F71).
        _ = try await calendarB.create(EventDraft(title: "Mum", starts: try at(6, 0), ends: try at(6, 0), allDay: true, yearly: true))
        await calendarA.settle()
        XCTAssertEqual(titles(calendarA)[0], ["Mum", "Market"])
        XCTAssertEqual(calendarA.days[0].entries[0].yearly, true)
        XCTAssertEqual(calendarA.note(for: calendarA.days[0].entries[0]), "Every year")
        await calendarA.step(months: 12)
        XCTAssertEqual(calendarA.days.map(\.name), ["2028-03-06"])
        XCTAssertEqual(calendarA.note(for: calendarA.days[0].entries[0]), "Every year, for 1 year now")
        await calendarA.step(months: -12)

        // A deleted event leaves its day.
        try await calendarB.delete(trip)
        await calendarA.settle()
        XCTAssertEqual(titles(calendarA), [["Mum", "Market"], ["Brunch"], ["Dinner, moved", "Late show"]])
    }
}
