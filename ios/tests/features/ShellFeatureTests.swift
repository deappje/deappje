import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import UIKit
import XCTest

/// What a wake-up reached, in order.
@MainActor
private final class RecordingTarget: WakeUpTarget {
    var calls: [String] = []

    func sync() async {
        calls.append("sync")
    }

    func refreshPending() async {
        calls.append("refreshPending")
    }

    func historyReady(requestId: Uuid, throughSeq: Int64, complete: Bool) async {
        calls.append("historyReady(\(requestId), \(throughSeq), \(complete))")
    }
}

/// Feature suite, "Wake-ups" and the first "Screens"
/// (docs/01-deappje/03-testing.md): the push dispatcher, and the screens
/// that existed before the sections, each against the model its view draws
/// from over a core on the in-memory server.
@MainActor
final class ShellFeatureTests: XCTestCase {
    private let world = World(seed: 16)

    func testF50WakeUps() async throws {
        let target = RecordingTarget()
        var logged: [String] = []
        let dispatcher = WakeUpDispatcher(target: target) { logged.append($0) }

        // head, keys, rotate, history: sync.
        for reason in ["head", "keys", "rotate", "history"] {
            target.calls = []
            let outcome = await dispatcher.dispatch(payload: ["reason": reason, "group_id": "g"])
            XCTAssertEqual(outcome, .handled(.sync), reason)
            XCTAssertEqual(target.calls, ["sync"], reason)
        }
        // key_request: the pending list, and no sync.
        target.calls = []
        var outcome = await dispatcher.dispatch(payload: ["reason": "key_request", "group_id": "g", "request_id": "r"])
        XCTAssertEqual(outcome, .handled(.keyRequest))
        XCTAssertEqual(target.calls, ["refreshPending"])
        // history_ready: historyReady with the payload's three values, then sync.
        target.calls = []
        outcome = await dispatcher.dispatch(payload: ["reason": "history_ready", "request_id": "r", "through_seq": "5", "complete": "true"])
        XCTAssertEqual(outcome, .handled(.historyReady(requestId: "r", throughSeq: 5, complete: true)))
        XCTAssertEqual(target.calls, ["historyReady(r, 5, true)", "sync"])
        // As APNs delivers it: {"aps": {"content-available": 1}, "wake": {...}}.
        target.calls = []
        outcome = await dispatcher.dispatch(userInfo: ["aps": ["content-available": 1], "wake": ["reason": "history_ready", "request_id": "q", "through_seq": "0", "complete": "false"]])
        XCTAssertEqual(outcome, .handled(.historyReady(requestId: "q", throughSeq: 0, complete: false)))
        XCTAssertEqual(target.calls, ["historyReady(q, 0, false)", "sync"])

        // An unknown reason is ignored, and so is a push that is no wake-up.
        target.calls = []
        outcome = await dispatcher.dispatch(payload: ["reason": "chat", "group_id": "g"])
        XCTAssertEqual(outcome, .ignored)
        outcome = await dispatcher.dispatch(userInfo: ["aps": ["alert": "hi"]])
        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(target.calls, [])
        XCTAssertEqual(logged, [], "an unknown reason is a newer server's, not a fault")

        // A malformed payload is ignored and logged.
        let malformed: [[AnyHashable: Any]] = [
            ["wake": ["reason": "history_ready", "request_id": "r"]],
            ["wake": ["reason": "history_ready", "request_id": "r", "through_seq": "five", "complete": "true"]],
            ["wake": ["group_id": "g"]],
            ["wake": "head"],
        ]
        for userInfo in malformed {
            outcome = await dispatcher.dispatch(userInfo: userInfo)
            XCTAssertEqual(outcome, .malformed, "\(userInfo)")
        }
        XCTAssertEqual(target.calls, [])
        XCTAssertEqual(logged.count, malformed.count, "\(logged)")
        XCTAssertTrue(logged.allSatisfy { $0.contains("cannot be read") }, "\(logged)")

        // The app's model is the target the app delegate dispatches to: a
        // `head` wake-up brings another device's post, a `key_request` one
        // the approver's list.
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Woken")
        let model = await appModel(a)
        let link = try await invite(a, g)
        _ = try await b.core.join(link: link)
        XCTAssertEqual(model.pending, [])
        outcome = await WakeUpDispatcher(target: model).dispatch(userInfo: ["aps": ["content-available": 1], "wake": ["reason": "key_request", "group_id": g]])
        XCTAssertEqual(outcome, .handled(.keyRequest))
        XCTAssertEqual(model.pending.map(\.userId), [userB])
        await model.approve(model.pending[0])
        _ = try await b.core.sync()
        let p = try await post(b, g, "from B")
        _ = try await b.core.sync()
        let before = await a.core.readObject(groupId: g, id: p)
        XCTAssertNil(before)
        outcome = await WakeUpDispatcher(target: model).dispatch(userInfo: ["aps": ["content-available": 1], "wake": ["reason": "head", "group_id": g, "head_seq": "9"]])
        XCTAssertEqual(outcome, .handled(.sync))
        let after = await a.core.readObject(groupId: g, id: p)
        XCTAssertEqual(after?.body, .post(Post(text: "from B")))

        // The app delegate's background notification entry is that
        // dispatcher over the app's model, and the token APNs gives goes to
        // the core. A phone launched by a push restores its session without
        // starting the foreground's timer.
        let c = try await world.phone(userA)
        let launched = AppModel(core: c.core, browser: NoBrowser())
        var asked = 0
        launched.registerForPush = { asked += 1 }
        await launched.start(activate: false)
        XCTAssertEqual(launched.state, .signedIn(userId: userA))
        XCTAssertEqual(asked, 1, "a token is asked for at every signed-in launch")
        XCTAssertFalse(launched.isSyncing)
        XCTAssertEqual(launched.groupRows, [], "nothing was synced yet")
        let delegate = AppDelegate(model: launched)
        var result = await delegate.received(userInfo: ["aps": ["content-available": 1], "wake": ["reason": "keys", "group_id": g]])
        XCTAssertEqual(result, .newData)
        XCTAssertEqual(launched.groupRows.map(\.id), [g], "the wake-up synced")
        XCTAssertFalse(launched.isSyncing, "and started no timer")
        result = await delegate.received(userInfo: ["aps": ["alert": "hello"]])
        XCTAssertEqual(result, .noData)
        result = await delegate.received(userInfo: ["wake": ["reason": "history_ready"]])
        XCTAssertEqual(result, .noData)
        await delegate.registered(deviceToken: Data([0xde, 0xad, 0xbe, 0xef]))
        XCTAssertNil(launched.lastError, "the server took the token")
    }

    func testF60SignIn() async throws {
        // Signed out: the sign-in screen, whose one button starts the
        // sign-in in the browser. Here the person closes the browser.
        let nobody = world.anonymous()
        let signedOut = AppModel(core: nobody.core, browser: NoBrowser())
        XCTAssertEqual(signedOut.screen, .starting)
        await signedOut.start()
        XCTAssertEqual(signedOut.screen, .signIn)
        XCTAssertEqual(signedOut.state, .signedOut)
        XCTAssertEqual(signedOut.groupRows, [])
        XCTAssertFalse(signedOut.isSyncing)

        // Signed in: the groups list, each group by its name.
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g1 = try await newGroup(a, "Family")
        let g2 = try await newGroup(a, "Friends")
        let model = await appModel(a)
        XCTAssertEqual(model.screen, .groups)
        XCTAssertEqual(model.state, .signedIn(userId: userA))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: model.groupRows.map { ($0.id, $0.name) }), [g1: "Family", g2: "Friends"])
        XCTAssertTrue(model.groupRows.allSatisfy { !$0.waiting && !$0.isSubgroup && $0.role == "admin" })
        XCTAssertNil(model.lastError)

        // Signing out is the sign-in screen again.
        await model.signOut()
        XCTAssertEqual(model.screen, .signIn)
        XCTAssertEqual(model.groupRows, [])
    }

    func testF61Groups() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let modelA = await appModel(a)
        XCTAssertEqual(modelA.groupRows, [])

        // Create shows the new group, by its name, held.
        let created = await modelA.createGroup(name: "Hiking")
        let g = try XCTUnwrap(created)
        XCTAssertEqual(modelA.groupRows, [AppModel.GroupRow(id: g, name: "Hiking", isSubgroup: false, waiting: false, role: "admin")])
        let stored = await a.core.readObject(groupId: g, id: a.core.groupProfileId(groupId: g))
        XCTAssertEqual(stored?.body, profile("Hiking"))
        XCTAssertEqual(stored?.pending, false)

        // A subgroup is listed under its parent.
        let sub = await modelA.createGroup(name: "Hiking, the surprise", parentGroupId: g)
        XCTAssertEqual(modelA.groupRows.map(\.id), [g, try XCTUnwrap(sub)])
        XCTAssertEqual(modelA.groupRows.map(\.isSubgroup), [false, true])

        // Join by link shows the group without keys, in its waiting state.
        let link = try await invite(a, g)
        let modelB = await appModel(b)
        XCTAssertEqual(modelB.groupRows, [])
        let joined = await modelB.join(link: link)
        XCTAssertEqual(joined?.groupId, g)
        XCTAssertEqual(modelB.groupRows, [AppModel.GroupRow(id: g, name: nil, isSubgroup: false, waiting: true, role: "member")])
        XCTAssertNil(modelB.lastError)
        let asked = try await a.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(asked.count, 1)

        // A link the system opens the app with joins the same way; opened
        // before the sign-in, it is joined after it.
        let (userC, _, _) = world.users()
        let c = try await world.phone(userC)
        let another = try await invite(a, g)
        let opened = try XCTUnwrap(URL(string: another.replacingOccurrences(of: World.origin, with: "deappje:/")))
        XCTAssertEqual(opened.scheme, "deappje")
        let modelC = AppModel(core: c.core, browser: NoBrowser())
        let taken = await modelC.open(opened)
        XCTAssertTrue(taken)
        XCTAssertEqual(modelC.groupRows, [])
        await modelC.start()
        modelC.deactivated()
        XCTAssertEqual(modelC.groupRows.map(\.id), [g])
        XCTAssertEqual(modelC.groupRows.map(\.waiting), [true])
        let other = await modelC.open(try XCTUnwrap(URL(string: "deappje://login?code=abc")))
        XCTAssertFalse(other, "the sign-in's return is not an invite")

        // A link that is none is said, and nothing is joined.
        let nothing = await modelB.join(link: "https://app.example/elsewhere")
        XCTAssertNil(nothing)
        XCTAssertEqual(modelB.lastError, "That is not an invite link.")
        XCTAssertEqual(modelB.groupRows.count, 1)
    }

    func testF62Approvals() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Us")
        let link = try await invite(a, g)
        _ = try await b.core.join(link: link)

        // The request shows B's fingerprint, and that the invite vouches for it.
        let model = await appModel(a)
        let fingerprintOfB = await b.core.fingerprint()
        XCTAssertEqual(model.pending.count, 1)
        XCTAssertEqual(model.pending[0].fingerprint, fingerprintOfB)
        XCTAssertEqual(model.pending[0].userId, userB)
        XCTAssertEqual(model.pending[0].platform, "ios")
        XCTAssertEqual(model.pending[0].advice, .invite)
        XCTAssertEqual(model.groupNames[model.pending[0].groupId], "Us")

        // Approving removes it, and B gets the key.
        await model.approve(model.pending[0])
        XCTAssertEqual(model.pending, [])
        let left = try await a.core.pendingKeyRequests().filter { $0.groupId == g }
        XCTAssertEqual(left, [])
        let received = try await b.core.sync()
        XCTAssertEqual(received.keysReceived, [g])

        // A device of one's own came through no invite: it is listed with
        // its code, so the person knows which device asks; a tap is told
        // to scan it, and its pairing code approves it.
        let a2 = try await world.phone(userA)
        _ = try await a2.core.sync()
        await model.refreshPending()
        let fingerprintOfA2 = await a2.core.fingerprint()
        XCTAssertEqual(model.pending.map(\.fingerprint), [fingerprintOfA2])
        XCTAssertEqual(model.pending[0].advice, .pair)
        XCTAssertEqual(model.pending[0].userId, userA)
        await model.approve(model.pending[0])
        XCTAssertEqual(model.lastError, "Nothing is shared with that device that its keys could be sealed under. Scan its QR, paste its code, or send it an invite link.")
        XCTAssertEqual(model.pending.count, 1)
        let none = try await a2.core.sync()
        XCTAssertEqual(none.keysReceived, [])
        let codeOfA2 = await a2.core.pairingCode()
        let paired = await model.pair(scanned: codeOfA2)
        XCTAssertTrue(paired)
        XCTAssertEqual(model.pending, [])
        let own = try await a2.core.sync()
        XCTAssertEqual(own.keysReceived, [g])
        // What the other screen shows to compare with is this device's own code.
        let fingerprintOfA = await a.core.fingerprint()
        XCTAssertEqual(model.fingerprint, fingerprintOfA)
    }

    func testF63Timeline() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Us")
        try await addMember(a, b, g)
        let first = try await post(a, g, "first, by A")
        try await syncAll(a, b)
        let second = try await post(b, g, "second, by B")
        try await syncAll(b, a)

        let model = await appModel(a)
        let timeline = TimelineModel(context: model.context(for: g))
        await timeline.load()
        func texts() -> [String] { timeline.posts.map(TimelineModel.text(of:)) }
        // Newest first.
        XCTAssertEqual(texts(), ["second, by B", "first, by A"])
        // Edit and delete on own posts only.
        XCTAssertEqual(timeline.posts.map(timeline.canChange), [false, true])
        XCTAssertEqual(timeline.posts.map(timeline.authorName), [String(userB.prefix(8)), "You"])

        // Compose: the post is at the top, and the sync after it landed it.
        let third = try await timeline.post("third, by A")
        XCTAssertEqual(texts(), ["third, by A", "second, by B", "first, by A"])
        XCTAssertEqual(timeline.posts[0].pending, false)
        XCTAssertTrue(timeline.canChange(timeline.posts[0]))
        _ = try await b.core.sync()
        let atB = await b.core.listObjects(groupId: g).of(.post)
        XCTAssertEqual(Set(atB.map(\.id)), [first, second, third])

        // Edit one's own: the text, marked as edited.
        try await timeline.edit(first, text: "first, by A, edited")
        XCTAssertEqual(texts(), ["third, by A", "second, by B", "first, by A, edited"])
        XCTAssertGreaterThan(timeline.posts[2].editedAtMs, timeline.posts[2].authoredAtMs)
        _ = try await b.core.sync()
        let edited = await b.core.readObject(groupId: g, id: first)
        XCTAssertEqual(edited?.body, .post(Post(text: "first, by A, edited")))
        // Another member's is refused by the core, and the screen says why.
        do {
            try await timeline.edit(second, text: "A's words")
            XCTFail("another member's post was edited")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "forbidden")
        }
        XCTAssertNotNil(timeline.lastError)
        XCTAssertEqual(texts(), ["third, by A", "second, by B", "first, by A, edited"])

        // Delete one's own.
        try await timeline.delete(third)
        XCTAssertEqual(texts(), ["second, by B", "first, by A, edited"])
        XCTAssertNil(timeline.lastError)
        _ = try await b.core.sync()
        let left = await b.core.listObjects(groupId: g).of(.post)
        XCTAssertEqual(left.count, 2)
    }

    func testF64SyncIndicator() async throws {
        let (userA, _, _) = world.users()
        let a = try await world.phone(userA)
        let g = try await newGroup(a, "Flaky")
        let model = await appModel(a)
        XCTAssertEqual(model.groupRows.map(\.name), ["Flaky"])
        XCTAssertFalse(model.offline)

        // An outage shows the offline state, and no error banner beside it.
        world.server.setOutage(outage: true)
        await model.sync()
        XCTAssertTrue(model.offline)
        XCTAssertNil(model.lastError)
        // What the phone holds stays on the screen, and a write is kept.
        XCTAssertEqual(model.groupRows.map(\.name), ["Flaky"])
        let timeline = TimelineModel(context: model.context(for: g))
        let p = try await timeline.post("written offline")
        XCTAssertEqual(timeline.posts.map(\.id), [p])
        XCTAssertEqual(timeline.posts[0].pending, true)
        XCTAssertTrue(model.offline)

        // The server is back: the next sync clears it and lands the write.
        world.server.setOutage(outage: false)
        let revision = model.revision
        await model.sync()
        XCTAssertFalse(model.offline)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.revision, revision + 1)
        await timeline.load()
        XCTAssertEqual(timeline.posts[0].pending, false)

        // The same when it is the phone that has no network: the request
        // never leaves, the core answers `api` / `unavailable`, and the
        // screen says offline, not an error.
        let (userB, _, _) = world.users()
        let b = try await world.phone(userB)
        let h = try await newGroup(b, "No bars")
        let modelB = await appModel(b)
        world.server.setOffline(offline: true)
        let refused = await failure { try await b.core.sync() }
        XCTAssertEqual(refused?.kind, "api")
        XCTAssertEqual(refused?.code, "unavailable")
        await modelB.sync()
        XCTAssertTrue(modelB.offline)
        XCTAssertNil(modelB.lastError)
        XCTAssertEqual(modelB.groupRows.map(\.name), ["No bars"])
        let offline = TimelineModel(context: modelB.context(for: h))
        let q = try await offline.post("no network")
        XCTAssertEqual(offline.posts.map(\.id), [q])
        XCTAssertEqual(offline.posts[0].pending, true)
        XCTAssertEqual(modelB.offlineNote, "Offline. This is what the phone last heard. What you write is kept and sent when the connection is back.")
        world.server.setOffline(offline: false)
        await modelB.sync()
        XCTAssertNil(modelB.offlineNote)
        XCTAssertFalse(modelB.offline)
        await offline.load()
        XCTAssertEqual(offline.posts[0].pending, false)
    }
}
