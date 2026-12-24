import CoreGraphics
import DeappjeApp
import DeappjeCore
import Foundation
import ImageIO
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

    func testF18PartsOfTheServerDown() async throws {
        let (a, b, g) = try await pair("Flaky")
        let modelA = await appModel(a)
        let timeline = TimelineModel(context: modelA.context(for: g))
        let picture = try Media.prepare(try testImage(), quality: .standard)
        let first = try await timeline.post("Before anything broke", photos: [picture])
        let firstPhoto = try XCTUnwrap(timeline.photos(of: first).first)
        XCTAssertNil(modelA.lastError)

        // The bucket down: a post with a photo is written all the same,
        // but the file waits, and with it the photo that names it. A part
        // of the server nobody reaches is the offline state (the core's
        // `unreachable`), not an error: the footer says what is written is
        // kept.
        world.server.setOutageOf(part: .bucket, outage: true)
        let second = try await timeline.post("While the bucket was down", photos: [picture])
        let waiting = try XCTUnwrap(timeline.photos(of: second).first)
        XCTAssertTrue(modelA.offline)
        XCTAssertTrue(modelA.groupsFresh)
        XCTAssertEqual(modelA.offlineNote, "Offline. What you write is kept and sent when the connection is back.")
        XCTAssertNil(modelA.lastError)
        XCTAssertEqual(waiting.pending, true)
        XCTAssertFalse(world.server.hasBlob(key: "g/\(g)/o/\(waiting.id)/full"))
        // A file that is there is not told gone while the bucket is down:
        // the photo says it could not be fetched, and nobody is asked.
        var fetchFailure: Error?
        do {
            _ = try await timeline.fullImage(of: firstPhoto.id)
        } catch {
            fetchFailure = error
        }
        XCTAssertNotNil(fetchFailure)
        XCTAssertFalse(fetchFailure is FileGone)
        XCTAssertTrue(ErrorText.isOutage(try XCTUnwrap(fetchFailure)))
        // The bucket back: the next sync sends the file and the photo.
        world.server.setOutageOf(part: .bucket, outage: false)
        await modelA.sync()
        XCTAssertFalse(modelA.offline)
        XCTAssertNil(modelA.lastError)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(waiting.id)/full"))
        await timeline.load()
        XCTAssertEqual(timeline.photos(of: second).first?.pending, false)

        // The relay down: the groups are still listed fresh, the write
        // waits, and it lands when the relay is back.
        world.server.setOutageOf(part: .relay, outage: true)
        let third = try await timeline.post("While the relay was down")
        XCTAssertEqual(timeline.posts.first?.id, third)
        XCTAssertEqual(timeline.posts.first?.pending, true)
        XCTAssertTrue(modelA.groupsFresh)
        XCTAssertTrue(modelA.offline)
        XCTAssertNil(modelA.lastError)
        world.server.setOutageOf(part: .relay, outage: false)
        await modelA.sync()
        XCTAssertFalse(modelA.offline)
        XCTAssertNil(modelA.lastError)
        await timeline.load()
        XCTAssertEqual(timeline.posts.first?.pending, false)

        // The group service down: offline, on what the phone last heard.
        world.server.setOutageOf(part: .group, outage: true)
        await modelA.sync()
        XCTAssertTrue(modelA.offline)
        XCTAssertFalse(modelA.groupsFresh)
        XCTAssertNil(modelA.lastError)
        XCTAssertEqual(modelA.groupRows.map(\.name), ["Flaky"])
        world.server.setOutageOf(part: .group, outage: false)
        await modelA.sync()
        XCTAssertFalse(modelA.offline)
        XCTAssertTrue(modelA.groupsFresh)
        _ = try await b.core.sync()
        let arrived = await b.core.readObject(groupId: g, id: third)
        XCTAssertEqual(arrived?.body, .post(Post(text: "While the relay was down")))
    }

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
        // nobody's: the sign-in screen, saying the sign-in service cannot
        // be reached (never that a sign-in failed), with a retry.
        let (userC, _, _) = world.users()
        let c = try await world.phone(userC)
        world.server.signIn(token: "tok-never-answered", userId: userC)
        await c.core.setSessionToken(token: "tok-never-answered")
        world.server.setOffline(offline: true)
        let unknown = await started(world.restarted(c))
        XCTAssertEqual(unknown.state, .signedOut)
        XCTAssertEqual(unknown.groupRows, [])
        XCTAssertEqual(unknown.lastError, ErrorText.signInUnreachable)
        XCTAssertEqual(unknown.signInRetry, .session)
        // Tried again while nobody answers: the same.
        await unknown.retrySignIn()
        XCTAssertEqual(unknown.state, .signedOut)
        XCTAssertEqual(unknown.lastError, ErrorText.signInUnreachable)
        XCTAssertEqual(unknown.signInRetry, .session)
        // Tried again with the server there, the same session signs in.
        world.server.setOffline(offline: false)
        await unknown.retrySignIn()
        unknown.deactivated()
        XCTAssertEqual(unknown.state, .signedIn(userId: userC))
        XCTAssertNil(unknown.lastError)
        XCTAssertNil(unknown.signInRetry)
    }

    func testTheSignInServiceAwayIsNoFailedSignIn() async throws {
        // Signed out, the sign-in service away: the screen says it cannot
        // be reached and offers to try again; nothing says signing in failed.
        let nobody = await started(world.anonymous())
        XCTAssertEqual(nobody.screen, .signIn)
        world.server.setOutageOf(part: .kratos, outage: true)
        await nobody.signIn()
        XCTAssertEqual(nobody.state, .signedOut)
        XCTAssertEqual(nobody.lastError, ErrorText.signInUnreachable)
        XCTAssertEqual(nobody.signInRetry, .login)
        XCTAssertFalse(nobody.lastError?.contains("failed") ?? true)
        // The same with no network at all.
        world.server.setOutageOf(part: .kratos, outage: false)
        world.server.setOffline(offline: true)
        await nobody.retrySignIn()
        XCTAssertEqual(nobody.lastError, ErrorText.signInUnreachable)
        XCTAssertEqual(nobody.signInRetry, .login)
        // Back: the retry starts the sign-in again. The model server has no
        // login flow, so this one fails as a sign-in, said as one, and no
        // retry is offered for it.
        world.server.setOffline(offline: false)
        await nobody.retrySignIn()
        XCTAssertNil(nobody.signInRetry)
        let said = try XCTUnwrap(nobody.lastError)
        XCTAssertTrue(said.hasPrefix("Signing in failed"), said)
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

    func testF44RefusedWritesAreTold() async throws {
        let (a, b, g) = try await pair("Camping")
        let modelB = await appModel(b)
        let timelineB = TimelineModel(context: modelB.context(for: g))
        let listsB = ListsModel(context: modelB.context(for: g))
        let own = try await timelineB.post("Mine, to delete later")
        let list = try await listsB.createList(title: "Shopping")
        await modelB.sync()
        XCTAssertEqual(modelB.notices, [])

        // Without a network B writes a new post, renames the list and
        // deletes a post of its own; meanwhile A makes B a viewer.
        world.server.setOffline(offline: true)
        let fresh = try await timelineB.post("We leave at nine, bring the big tent")
        try await listsB.rename(list, title: "Shopping for Saturday")
        try await timelineB.delete(own)
        XCTAssertEqual(timelineB.posts.map(\.id), [fresh])
        world.server.setOffline(offline: false)
        try await a.core.setMemberRole(groupId: g, userId: b.userId, role: "viewer")

        // B's sync is no failure. Each write that did not go is told once,
        // in words, with what B wrote; the screens show what the server has.
        await modelB.sync()
        XCTAssertNil(modelB.lastError)
        XCTAssertFalse(modelB.offline)
        XCTAssertEqual(modelB.notices.count, 3)
        let told = modelB.notices.map(\.text)
        XCTAssertTrue(told.contains { $0.hasPrefix("Your new post in Camping was not sent, and is gone from this phone. The server's reason: ") && $0.contains("viewer") }, "\(told)")
        XCTAssertTrue(told.contains { $0.hasPrefix("Your change to a list in Camping was not kept: it is as it was before.") }, "\(told)")
        XCTAssertTrue(told.contains { $0.hasPrefix("Something you deleted in Camping is back: deleting it was refused.") }, "\(told)")
        XCTAssertEqual(Set(modelB.notices.map(\.words)), ["We leave at nine, bring the big tent", "Shopping for Saturday", nil])
        await timelineB.load()
        await listsB.load()
        XCTAssertEqual(timelineB.posts.map(\.id), [own])
        XCTAssertEqual(timelineB.posts.map(\.pending), [false])
        XCTAssertEqual(listsB.lists.map { $0.body.todoList?.title }, ["Shopping"])
        // B is a viewer now, and the screens offer no write.
        XCTAssertEqual(modelB.groupRows.map(\.role), ["viewer"])
        XCTAssertFalse(modelB.context(for: g).canWrite)

        // Said once: the next sync refuses nothing and tells nothing new.
        await modelB.sync()
        XCTAssertEqual(modelB.notices.count, 3)
        for notice in modelB.notices {
            modelB.dismiss(notice)
        }
        XCTAssertEqual(modelB.notices, [])

        // An outage is no refusal: A's write waits, nothing is told, and
        // the next sync lands it.
        let modelA = await appModel(a)
        let timelineA = TimelineModel(context: modelA.context(for: g))
        world.server.setOutageOf(part: .relay, outage: true)
        let waits = try await timelineA.post("Written while the relay was down")
        XCTAssertEqual(modelA.notices, [])
        XCTAssertEqual(timelineA.posts.first?.pending, true)
        world.server.setOutageOf(part: .relay, outage: false)
        await timelineA.settle()
        XCTAssertEqual(timelineA.posts.first?.id, waits)
        XCTAssertEqual(timelineA.posts.first?.pending, false)
        XCTAssertEqual(modelA.notices, [])
    }

    func testF44ARefusedNoteSaysWhatItSaid() async throws {
        let (a, b, g) = try await pair("Camping")
        let modelB = await appModel(b)
        let notesB = NotesModel(context: modelB.context(for: g))
        let note = try await notesB.createNote(title: "Packing")
        let editor = notesB.editor(for: note)
        await editor.open()

        // Written without a network while A makes B a viewer: the note's
        // writing is refused for good, and the notice has the note's
        // words, which the core hands beside the bytes it alone reads.
        world.server.setOffline(offline: true)
        editor.text = "Tent, stove, the big pan"
        try await editor.save()
        world.server.setOffline(offline: false)
        try await a.core.setMemberRole(groupId: g, userId: b.userId, role: "viewer")
        await modelB.sync()
        XCTAssertNil(modelB.lastError)
        let told = try XCTUnwrap(modelB.notices.first { $0.text.hasPrefix("What you wrote in a note in Camping was not sent") }, "\(modelB.notices)")
        XCTAssertEqual(told.words, "Tent, stove, the big pan")
    }

    func testSyncFailuresInWords() throws {
        let g = "20000000-0000-4000-8000-000000000001"
        let h = "20000000-0000-4000-8000-000000000002"
        let names = [g: "Camping"]
        // Nobody reached is the offline state: nothing to say as an error.
        XCTAssertNil(ErrorText.describe(.unreachable, in: "Camping"))
        XCTAssertNil(AppModel.failureText([(g, .unreachable), (nil, .unreachable)], names: names))
        XCTAssertNil(AppModel.failureText([], names: names))

        // Every other kind in words, once per group and kind, each group by
        // its name, never its id; an unreachable part among them says
        // nothing.
        let said = try XCTUnwrap(AppModel.failureText([
            (g, .unreachable),
            (g, .serverFailed(detail: "boom")),
            (g, .serverFailed(detail: "boom again")),
            (g, .refused(code: "permission_denied", detail: "not a member")),
            (g, .refused(code: "not_found", detail: "no such group")),
            (g, .refused(code: "invalid_argument", detail: "value too large.")),
            (h, .noKey),
            (g, .other(detail: "a value did not open")),
            (nil, .refused(code: "failed_precondition", detail: "")),
        ], names: names))
        XCTAssertEqual(said.components(separatedBy: "\n"), [
            "Part of the last sync did not go through. It is tried again at the next one.",
            "The server ran into a problem in Camping.",
            "The server did not let this phone into Camping: you may no longer be a member.",
            "The server no longer has something in Camping this phone asked for.",
            "The server refused something in Camping: value too large.",
            "This phone has no key of a group yet. A member approves it, and it reads the group from then on.",
            "Something went wrong on this phone in Camping: a value did not open.",
            "The server refused something.",
        ])
        XCTAssertFalse(said.contains(g))
        XCTAssertFalse(said.contains(h))
    }

    func testANewerObjectInWords() {
        let error = CoreError.NewerObject(id: "20000000-0000-4000-8000-000000000003", schemaVersion: 3, supportedVersion: 2)
        XCTAssertEqual(ErrorText.describe(error), "This was changed in a newer version of deappje. Update the app to edit it.")
        XCTAssertEqual(error.kind, "newer_object")
    }

    func testF55AFileTheStorageNeverTakes() async throws {
        let (a, _, g) = try await pair("Films")
        let modelA = await appModel(a)
        let money = MoneyModel(context: modelA.context(for: g))
        try await money.ensureGeneralPool()
        let film = try await money.addExpense(to: money.generalPoolId, ExpenseDraft(description: "Film night", amount: 3000, paidBy: a.userId, participants: [Participant(userId: a.userId, share: 1)], kind: .ticket))
        // A ticket file over what the storage takes: attached all the
        // same, refused by the sync that would upload it, and told.
        let tooBig = TicketFile(bytes: Data(repeating: 7, count: 25 * 1024 * 1024 + 1), name: "film.pdf", mediaType: "application/pdf")
        let share = try await money.addShare(to: film, holder: a.userId, file: tooBig)
        await modelA.sync()
        XCTAssertNil(modelA.lastError)
        let told = modelA.notices.map(\.text)
        XCTAssertEqual(told.count, 1, "\(told)")
        XCTAssertTrue(told[0].contains("ticket in Films"), "\(told)")
        await money.load()
        XCTAssertFalse(world.server.hasBlob(key: "g/\(g)/o/\(share)/file"))
        XCTAssertNil(money.snapshot[share]?.body.ticketShare?.file)
    }

    func testF36FilesAndWhoSendsThem() async throws {
        let (a, _, g) = try await pair("Album")
        let (userV, _, _) = world.users()
        let v = try await world.phone(userV)
        try await addMember(a, v, g, role: "viewer")
        let picture = try Media.prepare(try testImage(), quality: .standard)

        // A viewer is offered no composer, and the core takes neither the
        // post nor a file from one: nothing waits, nothing reaches the bucket.
        let modelV = await appModel(v)
        let viewer = TimelineModel(context: modelV.context(for: g))
        XCTAssertFalse(viewer.context.canWrite)
        let refused = await failure { try await viewer.post("Not mine to write", photos: [picture]) }
        XCTAssertEqual(refused?.kind, "forbidden")
        let file = await failure { try await v.core.attachFile(groupId: g, objectId: a.core.groupProfileId(groupId: g), slot: "full", bytes: picture.full) }
        XCTAssertEqual(file?.kind, "forbidden")
        await viewer.load()
        XCTAssertEqual(viewer.posts, [])
        XCTAssertEqual(v.storage.keys(prefix: "f/"), [])

        // A member's photo lands, and the viewer sees it full size. Its
        // reference says what the file is called and what kind it is.
        let modelA = await appModel(a)
        let timeline = TimelineModel(context: modelA.context(for: g))
        let posted = try await timeline.post("From the top", photos: [picture])
        await modelV.sync()
        await viewer.load()
        let photo = try XCTUnwrap(viewer.photos(of: posted).first)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(photo.id)/full"))
        let seen = try await viewer.fullImage(of: photo.id)
        XCTAssertEqual(seen, picture.full)
        XCTAssertEqual(photo.body.photo?.full?.name, "photo.jpg")
        XCTAssertEqual(photo.body.photo?.full?.mediaType, "image/jpeg")

        // Made a member, the same post goes.
        try await a.core.setMemberRole(groupId: g, userId: v.userId, role: "member")
        await modelV.sync()
        let promoted = TimelineModel(context: modelV.context(for: g))
        XCTAssertTrue(promoted.context.canWrite)
        let own = try await promoted.post("Now mine to write", photos: [picture])
        XCTAssertNil(promoted.lastError)
        let ownPhoto = try XCTUnwrap(promoted.photos(of: own).first)
        XCTAssertEqual(ownPhoto.pending, false)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(ownPhoto.id)/full"))
    }

    func testF37AFileTheServerLetGo() async throws {
        let (a, b, g) = try await pair("Concert")
        let modelA = await appModel(a)
        let modelB = await appModel(b)
        let moneyA = MoneyModel(context: modelA.context(for: g))
        let moneyB = MoneyModel(context: modelB.context(for: g))
        try await moneyA.ensureGeneralPool()
        let concert = try await moneyA.addExpense(to: moneyA.generalPoolId, ExpenseDraft(description: "Concert", amount: 9000, paidBy: a.userId, participants: [Participant(userId: a.userId, share: 1), Participant(userId: b.userId, share: 1)], kind: .ticket))
        let pdf = Data("%PDF-1.7 row 12 seat 4".utf8)
        let seat = try await moneyA.addShare(to: concert, holder: b.userId, file: TicketFile(bytes: pdf, name: "seat.pdf", mediaType: "application/pdf"))
        await modelA.sync()
        // B holds the ticket, so B's phone fetched it at its sync and keeps it.
        await modelB.sync()
        await moneyB.load()
        XCTAssertTrue(moneyB.isPinned(try XCTUnwrap(moneyB.snapshot[seat])))
        XCTAssertFalse(moneyA.isPinned(try XCTUnwrap(moneyA.snapshot[seat])), "not A's ticket: A keeps no copy")

        // Four weeks on the server has let the file go. A opens the ticket:
        // the screen says the file is gone and that the group's other
        // phones were asked for it.
        world.server.advance(ms: windowMs)
        world.server.expireFiles()
        XCTAssertFalse(world.server.hasBlob(key: "g/\(g)/o/\(seat)/file"))
        var gone: FileGone?
        do {
            _ = try await moneyA.file(of: seat)
        } catch let missing as FileGone {
            gone = missing
        }
        XCTAssertEqual(gone, FileGone(asked: true))
        XCTAssertEqual(gone?.text, "The server no longer keeps this file. The group's other phones were asked for it: it opens here once one that still has it has synced.")
        // B, who has the copy, needs no server for it.
        let kept = try await moneyB.file(of: seat)
        XCTAssertEqual(kept, pdf)

        // B's next sync hears the file is wanted and puts its kept copy back.
        await modelB.sync()
        XCTAssertNil(modelB.lastError)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(seat)/file"))
        XCTAssertEqual(modelB.notices, [], "serving a file is nothing to tell")

        // A's next sync is told it is back, once, and the ticket opens.
        await modelA.sync()
        XCTAssertEqual(modelA.notices.map(\.text), ["A file you asked for in Concert is back: another phone still had it. Open it again."])
        let again = try await moneyA.file(of: seat)
        XCTAssertEqual(again, pdf)
        await modelA.sync()
        XCTAssertEqual(modelA.notices.count, 1)
        modelA.dismiss(modelA.notices[0])

        // A photo nobody kept: asked for, never answered, and told gone
        // when the request has run out.
        let timelineA = TimelineModel(context: modelA.context(for: g))
        let timelineB = TimelineModel(context: modelB.context(for: g))
        let picture = try Media.prepare(try testImage(), quality: .standard)
        let posted = try await timelineA.post("Front row", photos: [picture])
        await modelB.sync()
        await timelineB.load()
        let photo = try XCTUnwrap(timelineB.photos(of: posted).first)
        let seen = try await timelineB.fullImage(of: photo.id)
        XCTAssertEqual(seen, picture.full)
        world.server.advance(ms: windowMs)
        world.server.expireFiles()
        gone = nil
        do {
            _ = try await timelineB.fullImage(of: photo.id)
        } catch let missing as FileGone {
            gone = missing
        }
        XCTAssertEqual(gone, FileGone(asked: true))
        // A's phone is asked and has no copy to give: nothing is supplied.
        await modelA.sync()
        XCTAssertNil(modelA.lastError)
        XCTAssertFalse(world.server.hasBlob(key: "g/\(g)/o/\(photo.id)/full"))
        world.windowPasses()
        await modelB.sync()
        XCTAssertEqual(modelB.notices.map(\.text), ["A file you asked for in Concert is gone: no phone in the group had it any more."])

        // In a group no other device holds there is nobody to ask.
        let alone = try await newGroup(a, "Just me")
        await modelA.sync()
        let own = TimelineModel(context: modelA.context(for: alone))
        let mine = try await own.post("Mine", photos: [picture])
        await own.load()
        let only = try XCTUnwrap(own.photos(of: mine).first)
        world.server.advance(ms: windowMs)
        world.server.expireFiles()
        gone = nil
        do {
            _ = try await own.fullImage(of: only.id)
        } catch let missing as FileGone {
            gone = missing
        }
        XCTAssertEqual(gone, FileGone(asked: false))
        XCTAssertEqual(gone?.text, "The server no longer keeps this file, and no other device in the group has it.")
    }

    /// A small picture, as a picker would hand it over.
    private func testImage() throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testF53AMemberWhoLeft() async throws {
        let (a, b, g) = try await pair("Leaving")
        let (userC, _, _) = world.users()
        let c = try await world.phone(userC)
        try await addMember(a, c, g)
        try await syncAll(a, b, c)
        let modelA = await appModel(a)
        let modelB = await appModel(b)
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1"])

        // B leaves from the members screen. No screen rotates anything:
        // A's app syncs as it does on every foreground, and the group has
        // its next key.
        let left = await modelB.leaveGroup(g)
        XCTAssertTrue(left)
        XCTAssertEqual(b.storage.keys(prefix: "k/\(g)/"), [])
        await modelA.sync()
        XCTAssertNil(modelA.lastError)
        XCTAssertEqual(modelA.notices, [])
        XCTAssertEqual(a.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        let members = MembersModel(context: modelA.context(for: g))
        await members.load()
        XCTAssertEqual(members.rows.map(\.userId), [a.userId, c.userId])

        // What A writes from then on, C reads after its own sync, and
        // B's phone holds nothing to read it with.
        let timeline = TimelineModel(context: modelA.context(for: g))
        let after = try await timeline.post("After B left")
        let modelC = await appModel(c)
        await modelC.sync()
        XCTAssertEqual(c.storage.keys(prefix: "k/\(g)/"), ["k/\(g)/1", "k/\(g)/2"])
        let read = await c.core.readObject(groupId: g, id: after)
        XCTAssertEqual(read?.body, .post(Post(text: "After B left")))
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows, [])
        let unread = await b.core.readObject(groupId: g, id: after)
        XCTAssertNil(unread)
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
