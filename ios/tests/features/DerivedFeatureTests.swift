import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Derivations" as a screen shows them
/// (docs/01-deappje/03-testing.md, F70 to F79): what no object holds
/// comes from one call of the core, and a scenario asserts that the model
/// shows what that call answers, never a number of the shell's own.
@MainActor
final class DerivedFeatureTests: XCTestCase {
    private let world = World(seed: 21)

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

    private func image(_ seed: UInt8) -> PreparedImage {
        PreparedImage(full: Data((0..<500).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }), width: 640, height: 480, thumbnail: Data([seed, 2, 3, 4]), takenAtMs: nil)
    }

    func testF70Timeline() async throws {
        let (a, b, g) = try await pair("Timeline")
        let timelineA = TimelineModel(context: context(a, g, role: "admin"))
        let timelineB = TimelineModel(context: context(b, g))
        let photosB = PhotosModel(context: context(b, g))

        // A posts; B puts a photo, a comment and a reaction under it, and
        // thirteen photos into an album: twelve within the hour, and one
        // more than an hour after the first.
        let p = try await timelineA.post("The lake, last summer")
        await timelineB.settle()
        let underPost = try await timelineB.addPhoto(image(1), to: p)
        let comment = try await timelineB.comment(on: p, text: "That light!")
        _ = try await timelineB.react(to: p, emoji: "❤️")
        let album = try await photosB.createAlbum(title: "Summer")
        var inAlbum: [Uuid] = []
        for i in 0..<12 {
            inAlbum.append(try await photosB.addPhoto(image(UInt8(10 + i)), to: album))
        }
        world.clock.advance(ms: hourMs + 60_000)
        let late = try await photosB.addPhoto(image(99), to: album)
        await timelineA.settle()
        await timelineB.settle()

        // The timeline is what the core answers, the same on both phones.
        let fromCoreA = await a.core.timeline(groupId: g, kinds: [], offset: 0, limit: 0)
        let fromCoreB = await b.core.timeline(groupId: g, kinds: [], offset: 0, limit: 0)
        XCTAssertEqual(timelineA.entries, fromCoreA)
        XCTAssertEqual(timelineB.entries, fromCoreB)
        XCTAssertFalse(timelineA.hasMore)
        XCTAssertEqual(timelineA.entries.map(\.kind), [.photoAdded, .photoAdded, .albumCreated, .post])
        XCTAssertEqual(timelineA.entries.map(\.kind), timelineB.entries.map(\.kind))

        // Activity is folded by the core and said in one line; the count
        // in the line is the entry's.
        let (one, twelve, made, post) = (timelineA.entries[0], timelineA.entries[1], timelineA.entries[2], timelineA.entries[3])
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one.objectIds, [late])
        XCTAssertEqual(timelineA.line(for: one), "Bob added a photo to Summer")
        XCTAssertEqual(twelve.count, 12)
        XCTAssertEqual(twelve.objectIds, inAlbum.reversed(), "newest first")
        XCTAssertEqual(twelve.actor, b.userId)
        XCTAssertEqual(twelve.subjectId, album)
        XCTAssertEqual(twelve.subjectTitle, "Summer")
        XCTAssertEqual(timelineA.line(for: twelve), "Bob added \(twelve.count) photos to Summer")
        XCTAssertEqual(timelineB.line(for: timelineB.entries[1]), "You added 12 photos to Summer")
        XCTAssertEqual(timelineA.line(for: made), "Bob made the album Summer")
        // Each leads to what it is about.
        XCTAssertEqual(timelineA.target(of: one), .album(album))
        XCTAssertEqual(timelineA.target(of: twelve), .album(album))
        XCTAssertEqual(timelineA.target(of: made), .album(album))
        XCTAssertEqual(timelineA.target(of: post), TimelineTarget.none)

        // A post carries its photos, its comments and its reactions as the
        // core counted them; `mine` only for who reacted.
        XCTAssertEqual(timelineA.object(of: post)?.id, p)
        XCTAssertEqual(timelineA.line(for: post), "The lake, last summer")
        XCTAssertEqual(timelineA.photos(of: post).map(\.id), [underPost])
        XCTAssertEqual(timelineA.comments(of: post).map(\.id), [comment])
        XCTAssertEqual(post.reactions, [ReactionCount(emoji: "❤️", count: 1, mine: false)])
        XCTAssertEqual(timelineB.entries[3].reactions, [ReactionCount(emoji: "❤️", count: 1, mine: true)])
        _ = try await timelineA.react(to: p, emoji: "❤️")
        XCTAssertEqual(timelineA.entries[3].reactions, [ReactionCount(emoji: "❤️", count: 2, mine: true)])
        XCTAssertEqual(timelineA.posts.map(\.id), [p])

        // The filter keeps the kinds named; the pages are the core's.
        await timelineA.show([.post])
        XCTAssertEqual(timelineA.entries.map(\.kind), [.post])
        await timelineA.show([.photoAdded])
        XCTAssertEqual(timelineA.entries.map(\.count), [1, 12])
        await timelineA.show([])
        timelineA.pageSize = 2
        await timelineA.load()
        let firstPage = await a.core.timeline(groupId: g, kinds: [], offset: 0, limit: 2)
        XCTAssertEqual(timelineA.entries, firstPage)
        XCTAssertEqual(timelineA.entries.count, 2)
        XCTAssertTrue(timelineA.hasMore)
        await timelineA.loadMore()
        XCTAssertEqual(timelineA.entries.count, 4)
        XCTAssertFalse(timelineA.hasMore)
        timelineA.pageSize = 50

        // A post in a subgroup shows in the parent's timeline, under the
        // subgroup's name and leading to it, on a phone that holds both;
        // not on one that does not.
        let sub = try await a.core.createGroup(parentGroupId: g)
        _ = try await a.core.createObject(groupId: sub, parentId: nil, body: profile("The surprise"))
        _ = try await a.core.createObject(groupId: sub, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Anna", avatar: Data(), birthday: nil)))
        let secret = try await a.core.createObject(groupId: sub, parentId: nil, body: .post(Post(text: "Cake at eight")))
        await timelineA.settle()
        let elsewhere = try XCTUnwrap(timelineA.entries.first)
        XCTAssertEqual(elsewhere.kind, .post)
        XCTAssertEqual(elsewhere.groupId, sub)
        XCTAssertEqual(elsewhere.objectIds, [secret])
        XCTAssertTrue(timelineA.isElsewhere(elsewhere))
        XCTAssertEqual(timelineA.subgroupName(of: elsewhere), "The surprise")
        XCTAssertEqual(timelineA.line(for: elsewhere), "Cake at eight")
        XCTAssertEqual(timelineA.target(of: elsewhere), .group(sub))
        XCTAssertEqual(timelineA.posts.map(\.id), [p], "the group's own posts")
        await timelineB.settle()
        XCTAssertFalse(timelineB.entries.contains { $0.groupId == sub })
        // And still does after a restart without the server.
        let network = PhoneNetwork(to: world.server)
        network.down = true
        let restarted = world.restarted(a, via: network)
        let offline = TimelineModel(context: GroupContext(core: restarted.core, groupId: g, userId: a.userId))
        await offline.load()
        XCTAssertEqual(offline.entries.first?.groupId, sub)
        XCTAssertEqual(offline.subgroupName(of: try XCTUnwrap(offline.entries.first)), "The surprise")
        XCTAssertEqual(offline.entries.map(\.kind), timelineA.entries.map(\.kind))

        // A deleted album leaves no entry.
        try await photosB.delete(album)
        await timelineA.settle()
        XCTAssertEqual(timelineA.entries.map(\.kind), [.post, .post])
    }

    private var amsterdam: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam") ?? .gmt
        return calendar
    }

    private func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(amsterdam.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    func testF71Calendar() async throws {
        let (a, b, g) = try await pair("Calendar")
        let calendarA = CalendarModel(context: context(a, g, role: "admin"))
        let calendarB = CalendarModel(context: context(b, g))
        calendarA.calendar = amsterdam
        calendarB.calendar = amsterdam
        let membersA = MembersModel(context: context(a, g, role: "admin"))
        let membersB = MembersModel(context: context(b, g))

        // A timed event, an all-day event over four days, a yearly all-day
        // event from 1950, and two birthdays: one with a year, one on 29
        // February without.
        let dinner = try await calendarA.create(EventDraft(title: "Dinner", starts: try moment(2026, 11, 10, 19), ends: try moment(2026, 11, 10, 21), location: "The Pub"))
        let trip = try await calendarA.create(EventDraft(title: "Trip", starts: try moment(2026, 11, 12), ends: try moment(2026, 11, 15), allDay: true))
        let founding = try await calendarA.create(EventDraft(title: "Founding day", starts: try moment(1950, 11, 20), ends: try moment(1950, 11, 20), allDay: true, yearly: true))
        try await membersA.saveProfile(displayName: "Anna", birthday: Birthday(month: 11, day: 5, year: 1990), avatar: nil)
        try await membersB.saveProfile(displayName: "Bob", birthday: Birthday(month: 2, day: 29, year: nil), avatar: nil)
        await calendarA.settle()
        await calendarA.show(month: try moment(2026, 11, 1))
        await calendarB.show(month: try moment(2026, 11, 1))

        // November is what the core answers for it, the same on both.
        let range = calendarA.shownRange
        XCTAssertEqual([range.firstDay, range.lastDay], ["2026-11-01", "2026-11-30"])
        XCTAssertEqual(range.fromMs, Int64(try moment(2026, 11, 1).timeIntervalSince1970 * 1000))
        XCTAssertEqual(range.toMs, Int64(try moment(2026, 12, 1).timeIntervalSince1970 * 1000))
        let fromCore = try await a.core.calendar(groupId: g, firstDay: range.firstDay, lastDay: range.lastDay, fromMs: range.fromMs, toMs: range.toMs)
        XCTAssertEqual(calendarA.entries, fromCore)
        XCTAssertEqual(calendarB.entries, calendarA.entries)
        XCTAssertEqual(calendarA.entries.map(\.title), ["Anna", "Dinner", "Trip", "Founding day"])

        // The birthday, with the age it brings; the event with its
        // instants; the all-day one with its days; the yearly occurrence
        // with its years. Every number is the core's.
        let (birthday, timed, days, yearly) = (calendarA.entries[0], calendarA.entries[1], calendarA.entries[2], calendarA.entries[3])
        let profileOfA = a.core.memberProfileId(groupId: g, userId: a.userId)
        XCTAssertEqual(birthday.kind, .birthday)
        XCTAssertEqual(birthday.key, "\(profileOfA)@2026")
        XCTAssertEqual(birthday.userId, a.userId)
        XCTAssertEqual(birthday.years, 36)
        XCTAssertEqual(calendarA.note(for: birthday), "Birthday, turns \(birthday.years ?? 0)")
        XCTAssertNil(calendarA.event(of: birthday), "a birthday is its member's profile, not an event to edit")
        XCTAssertEqual(timed.key, dinner)
        XCTAssertEqual(timed.startsMs, Int64(try moment(2026, 11, 10, 19).timeIntervalSince1970 * 1000))
        XCTAssertEqual(calendarA.event(of: timed)?.id, dinner)
        XCTAssertNil(calendarA.note(for: timed))
        XCTAssertEqual([days.firstDay, days.lastDay], ["2026-11-12", "2026-11-15"])
        XCTAssertEqual(days.key, trip)
        XCTAssertEqual(yearly.key, "\(founding)@2026")
        XCTAssertEqual(yearly.years, 76)
        XCTAssertEqual(calendarA.note(for: yearly), "Every year, for 76 years now")
        // Under their days: an all-day entry under its first, a timed one
        // under the person's day it starts on.
        XCTAssertEqual(calendarA.days.map(\.name), ["2026-11-05", "2026-11-10", "2026-11-12", "2026-11-20"])
        XCTAssertEqual(calendarA.days.map { $0.entries.map(\.title) }, [["Anna"], ["Dinner"], ["Trip"], ["Founding day"]])

        // The 29 February falls on the 28th in 2027 and on the 29th in 2028.
        await calendarA.show(month: try moment(2027, 2, 10))
        XCTAssertEqual(calendarA.days.map(\.name), ["2027-02-28"])
        XCTAssertEqual(calendarA.entries.map(\.title), ["Bob"])
        XCTAssertEqual(calendarA.note(for: calendarA.entries[0]), "Birthday", "no year, no age")
        await calendarA.show(month: try moment(2028, 2, 10))
        XCTAssertEqual(calendarA.days.map(\.name), ["2028-02-29"])
        // An all-day entry that began before the month is under its first day.
        try await calendarA.update(trip, EventDraft(title: "Trip", starts: try moment(2026, 10, 30), ends: try moment(2026, 11, 2), allDay: true))
        await calendarA.show(month: try moment(2026, 11, 1))
        XCTAssertEqual(calendarA.days.first?.name, "2026-11-01")
        XCTAssertEqual(calendarA.days.first?.entries.map(\.title), ["Trip"])

        // An edit moves the entry on the other phone, a delete takes it away.
        var later = calendarA.draft(of: try XCTUnwrap(calendarA.snapshot[dinner]?.body.event))
        later.starts = try moment(2026, 11, 24, 19)
        later.ends = try moment(2026, 11, 24, 21)
        try await calendarA.update(dinner, later)
        await calendarB.settle()
        XCTAssertEqual(calendarB.days.last?.name, "2026-11-24")
        XCTAssertEqual(calendarB.days.last?.entries.map(\.title), ["Dinner"])
        try await calendarA.delete(dinner)
        await calendarB.settle()
        XCTAssertFalse(calendarB.entries.contains { $0.key == dinner })
    }

    func testF89CalendarMirror() async throws {
        let (a, _, g) = try await pair("Mirror")
        let phoneCalendar = MemoryDeviceCalendar()
        let preferences = Preferences()
        let mirror = CalendarMirror(core: a.core, device: phoneCalendar, preferences: preferences)
        let calendarA = CalendarModel(context: context(a, g, role: "admin"))
        calendarA.calendar = amsterdam
        let now = try moment(2026, 11, 10, 12)
        let dinner = try await calendarA.create(EventDraft(title: "Dinner", starts: try moment(2026, 11, 20, 19), ends: try moment(2026, 11, 20, 21), location: "The Pub"))
        let trip = try await calendarA.create(EventDraft(title: "Trip", starts: try moment(2026, 12, 12), ends: try moment(2026, 12, 15), allDay: true))
        try await MembersModel(context: context(a, g, role: "admin")).saveProfile(displayName: "Anna", birthday: Birthday(month: 11, day: 5, year: 1990), avatar: nil)
        let profileOfA = a.core.memberProfileId(groupId: g, userId: a.userId)

        // Off, nothing is asked and nothing is written.
        XCTAssertFalse(mirror.isOn(g))
        await mirror.refresh(g, title: "Mirror", now: now, calendar: amsterdam)
        XCTAssertEqual(phoneCalendar.asked, 0)
        XCTAssertTrue(phoneCalendar.calendars.isEmpty)

        // The person says no: it stays off, nothing is written, and the
        // screen says why.
        phoneCalendar.grants = false
        var on = await mirror.turnOn(g, title: "Mirror", now: now, calendar: amsterdam)
        XCTAssertFalse(on)
        XCTAssertFalse(mirror.isOn(g))
        XCTAssertTrue(phoneCalendar.calendars.isEmpty)
        XCTAssertNotNil(mirror.lastError)

        // The person says yes: one calendar for the group, holding what the
        // core derives for last month up to a year ahead, each copy keyed
        // by the entry's key.
        phoneCalendar.grants = true
        on = await mirror.turnOn(g, title: "Mirror", now: now, calendar: amsterdam)
        XCTAssertTrue(on)
        XCTAssertTrue(mirror.isOn(g))
        XCTAssertNil(mirror.lastError)
        XCTAssertEqual(Array(phoneCalendar.calendars.keys), [g])
        XCTAssertEqual(phoneCalendar.calendars[g]?.title, "Mirror")
        let range = calendarA.range(from: try moment(2026, 10, 1), through: try moment(2027, 11, 30))
        let derived = try await a.core.calendar(groupId: g, firstDay: range.firstDay, lastDay: range.lastDay, fromMs: range.fromMs, toMs: range.toMs)
        var copies = await phoneCalendar.events(of: g)
        XCTAssertEqual(Set(copies.map(\.key)), Set(derived.map(\.key)))
        XCTAssertEqual(Set(copies.map(\.key)), [dinner, trip, "\(profileOfA)@2026", "\(profileOfA)@2027"])
        // A timed copy has the entry's instants; an all-day one the
        // person's first and last day; a birthday says it is one.
        let timed = try XCTUnwrap(copies.first { $0.key == dinner })
        XCTAssertEqual(timed, MirroredEvent(key: dinner, title: "Dinner", allDay: false, start: try moment(2026, 11, 20, 19), end: try moment(2026, 11, 20, 21), location: "The Pub"))
        let days = try XCTUnwrap(copies.first { $0.key == trip })
        XCTAssertEqual(days, MirroredEvent(key: trip, title: "Trip", allDay: true, start: try moment(2026, 12, 12), end: try moment(2026, 12, 15), location: ""))
        XCTAssertEqual(copies.first { $0.key == "\(profileOfA)@2026" }?.title, "Birthday: Anna")

        // An edit replaces the copy under the same key; nothing is doubled.
        var moved = calendarA.draft(of: try XCTUnwrap(calendarA.snapshot[dinner]?.body.event))
        moved.title = "Dinner, moved"
        moved.starts = try moment(2026, 11, 21, 19)
        moved.ends = try moment(2026, 11, 21, 22)
        try await calendarA.update(dinner, moved)
        await mirror.refresh(g, title: "Mirror", now: now, calendar: amsterdam)
        copies = await phoneCalendar.events(of: g)
        XCTAssertEqual(copies.count, 4)
        XCTAssertEqual(copies.first { $0.key == dinner }?.title, "Dinner, moved")
        XCTAssertEqual(copies.first { $0.key == dinner }?.start, try moment(2026, 11, 21, 19))

        // What left the derived calendar leaves the phone's: a deleted
        // event, and what time moved out of the window.
        try await calendarA.delete(trip)
        await mirror.refresh(g, title: "Mirror", now: now, calendar: amsterdam)
        copies = await phoneCalendar.events(of: g)
        XCTAssertEqual(Set(copies.map(\.key)), [dinner, "\(profileOfA)@2026", "\(profileOfA)@2027"])
        await mirror.refresh(g, title: "Mirror", now: try moment(2027, 1, 10), calendar: amsterdam)
        copies = await phoneCalendar.events(of: g)
        XCTAssertEqual(Set(copies.map(\.key)), ["\(profileOfA)@2027"], "November 2026 is more than a month back; the birthday of 2028 is more than a year ahead")

        // The app keeps the mirror up after a sync that changed the group.
        let appCalendar = MemoryDeviceCalendar()
        let model = AppModel(core: a.core, browser: NoBrowser(), deviceCalendar: appCalendar)
        await model.start()
        model.deactivated()
        let turned = await model.calendarMirror.turnOn(g, title: "Mirror")
        XCTAssertTrue(turned)
        let tomorrow = Date().addingTimeInterval(24 * 3600)
        let soon = try await CalendarModel(context: model.context(for: g)).create(EventDraft(title: "Tomorrow", starts: tomorrow, ends: tomorrow.addingTimeInterval(3600)))
        let mirrored = await appCalendar.events(of: g)
        XCTAssertTrue(mirrored.contains { $0.key == soon }, "the write's own sync changed the group, and the mirror followed")

        // Off: the group's calendar leaves the phone.
        await mirror.turnOff(g)
        XCTAssertFalse(mirror.isOn(g))
        XCTAssertTrue(phoneCalendar.calendars.isEmpty)
    }

    func testF72Balances() async throws {
        let (a, b, g) = try await pair("Money")
        let moneyA = MoneyModel(context: context(a, g, role: "admin"))
        let moneyB = MoneyModel(context: context(b, g))
        moneyA.calendar = Days.utc
        moneyB.calendar = Days.utc
        let (userA, userB) = (a.userId, b.userId)
        func day(_ n: Int64) -> Date { Date(timeIntervalSince1970: Double(n * dayMs) / 1000) }
        try await moneyA.ensureGeneralPool()
        let general = moneyA.generalPoolId
        let trip = try await moneyA.createPool(title: "Ski trip")
        let both = [Participant(userId: userA, share: 0), Participant(userId: userB, share: 0)]

        // The form shows what each would bear before anything is written:
        // the core's split of the form as it stands, the odd cent included;
        // nothing for a form that does not hold together.
        let dinnerForm = ExpenseDraft(description: "Dinner", amount: 10001, paidBy: userA, participants: both, split: .equal, date: day(100))
        let preview = moneyA.shares(of: dinnerForm)
        XCTAssertEqual(preview.map(\.userId), [userA, userB])
        XCTAssertEqual(preview.map(\.amount), [5001, 5000], "the odd cent goes to the lower user id, says the core")
        XCTAssertEqual(moneyA.shares(of: ExpenseDraft(description: "Nobody's", amount: 10001, paidBy: userA, participants: [], date: day(100))), [])
        XCTAssertEqual(moneyA.shares(of: ExpenseDraft(description: "Short", amount: 9000, paidBy: userA, participants: [Participant(userId: userA, share: 4000), Participant(userId: userB, share: 4000)], split: .exact, date: day(100))), [])
        XCTAssertEqual(moneyA.balances(of: trip)?.expenses, 0, "nothing was written")

        // Written, the expense's page shows the same shares, the core's.
        let dinner = try await moneyA.addExpense(to: trip, dinnerForm)
        await moneyA.loadShares(of: dinner)
        XCTAssertEqual(moneyA.expenseShares[dinner], preview)
        let sharesFromCore = await a.core.expenseShares(groupId: g, expenseId: dinner)
        XCTAssertEqual(moneyA.expenseShares[dinner], sharesFromCore)
        let taxi = try await moneyA.addExpense(to: trip, ExpenseDraft(description: "Taxi", amount: 2400, paidBy: userB, participants: [Participant(userId: userA, share: 1), Participant(userId: userB, share: 2)], split: .weights, date: day(101)))
        let rooms = try await moneyA.addExpense(to: trip, ExpenseDraft(description: "Rooms", amount: 9000, paidBy: userB, participants: [Participant(userId: userA, share: 4000), Participant(userId: userB, share: 5000)], split: .exact, date: day(102)))
        await moneyA.loadShares(of: taxi)
        await moneyA.loadShares(of: rooms)
        XCTAssertEqual(moneyA.expenseShares[taxi]?.map(\.amount), [800, 1600])
        XCTAssertEqual(moneyA.expenseShares[rooms]?.map(\.amount), [4000, 5000])

        // The balances are what the core answers, the same on both phones,
        // the general pool first.
        await moneyB.settle()
        let fromCore = await a.core.poolBalances(groupId: g)
        XCTAssertEqual(moneyA.balances, fromCore)
        XCTAssertEqual(moneyB.balances, moneyA.balances)
        XCTAssertEqual(moneyA.balances.map(\.poolId), [general, trip])
        XCTAssertEqual(moneyA.balances.map(\.general), [true, false])
        XCTAssertEqual(moneyA.pools.map(MoneyModel.title(of:)), ["General", "Ski trip"])
        let one = await a.core.balances(groupId: g, poolId: trip)
        XCTAssertEqual(moneyA.balances(of: trip), one)
        let pool = try XCTUnwrap(moneyA.balances(of: trip))
        XCTAssertEqual(pool.expenses, 3)
        XCTAssertFalse(pool.settled)
        XCTAssertFalse(pool.archivable)
        let euros = try XCTUnwrap(pool.currencies.first)
        XCTAssertEqual(pool.currencies.map(\.currency), ["EUR"])
        XCTAssertEqual(euros.total, 10001 + 2400 + 9000)
        XCTAssertEqual(euros.balances.map(\.userId), [userA, userB])
        // What the list says of oneself is that member's `net`, in words.
        let netOfA = try XCTUnwrap(euros.balances.first { $0.userId == userA }).net
        XCTAssertEqual(moneyA.myNet(in: trip).map(\.net), [netOfA])
        XCTAssertEqual(moneyB.myNet(in: trip).map(\.net), [-netOfA])
        XCTAssertEqual(euros.settleUp.count, 1)
        let proposed = try XCTUnwrap(euros.settleUp.first)
        XCTAssertEqual(proposed.amount, abs(netOfA))
        XCTAssertFalse(moneyA.canArchive(trip))

        // "Settle up": the payment the core names, written down once it was
        // made, makes the pool settled on both phones, and archivable.
        let settlement = try await moneyB.record(proposed, in: trip, currency: "EUR", date: day(103))
        XCTAssertEqual(moneyB.snapshot[settlement]?.body.settlement, Settlement(from: proposed.from, to: proposed.to, amount: proposed.amount, currency: "EUR", date: 103 * dayMs))
        await moneyA.settle()
        for money in [moneyA, moneyB] {
            let settled = try XCTUnwrap(money.balances(of: trip))
            XCTAssertTrue(settled.settled)
            XCTAssertTrue(settled.archivable)
            XCTAssertEqual(settled.currencies.first?.settleUp, [])
            XCTAssertEqual(money.myNet(in: trip).map(\.net), [0])
            XCTAssertTrue(money.canArchive(trip))
        }
        // The general pool is never archivable; a viewer is offered nothing.
        XCTAssertEqual(moneyA.balances(of: general)?.archivable, false)
        XCTAssertFalse(moneyA.canArchive(general))
        let viewer = MoneyModel(context: context(a, g, role: "viewer"))
        await viewer.load()
        XCTAssertFalse(viewer.canArchive(trip))

        // A pool put away sorts last; a new expense in it makes it
        // unsettled again.
        let dinners = try await moneyA.createPool(title: "Dinners")
        XCTAssertEqual(moneyA.balances.map(\.poolId), [general, trip, dinners])
        try await moneyA.setArchived(trip, true)
        XCTAssertEqual(moneyA.balances.map(\.poolId), [general, dinners, trip])
        XCTAssertEqual(moneyA.pools.map(MoneyModel.title(of:)), ["General", "Dinners", "Ski trip"])
        _ = try await moneyA.addExpense(to: trip, ExpenseDraft(description: "Late bill", amount: 1000, paidBy: userA, participants: both, date: day(104)))
        XCTAssertEqual(moneyA.balances(of: trip)?.settled, false)
        XCTAssertEqual(moneyA.balances(of: trip)?.archivable, false)
        await moneyB.settle()
        XCTAssertEqual(moneyB.balances, moneyA.balances)
    }

    func testF73PollTallies() async throws {
        let (a, b, g) = try await pair("Polls")
        let pollsA = PollsModel(context: context(a, g, role: "admin"))
        let pollsB = PollsModel(context: context(b, g))
        func id() -> Uuid { UUID().uuidString.lowercased() }
        func counts(_ tally: PollTally?) -> [[UInt32]] { (tally?.options ?? []).map { [$0.yes, $0.maybe, $0.no] } }

        // A choice poll whose options are out of `pos` order in the value,
        // and a dates poll.
        let (pub, club, home) = (id(), id(), id())
        let asked = Poll(question: "Where?", kind: .choice, options: [PollOption(id: club, text: "Club", slot: nil, pos: 2), PollOption(id: home, text: "Home", slot: nil, pos: 3), PollOption(id: pub, text: "Pub", slot: nil, pos: 1)], multi: false, closesAt: nil)
        let choice = try await a.core.createObject(groupId: g, parentId: nil, body: .poll(asked))
        let dates = try await pollsA.createDatesPoll(question: "When?", slots: [Date(timeIntervalSince1970: Double(50 * dayMs) / 1000), Date(timeIntervalSince1970: Double(51 * dayMs) / 1000)])
        await pollsA.settle()
        await pollsB.settle()

        // Before a vote: the options in order, no count, nothing in the lead.
        let fromCore = await a.core.pollTally(groupId: g, pollId: choice)
        let empty = try XCTUnwrap(pollsA.tally(of: choice))
        XCTAssertEqual(empty, fromCore)
        XCTAssertEqual(empty.options.map(\.text), ["Pub", "Club", "Home"])
        XCTAssertEqual(counts(empty), [[0, 0, 0], [0, 0, 0], [0, 0, 0]])
        XCTAssertEqual(empty.leading, [])
        XCTAssertEqual(empty.voters, 0)
        XCTAssertFalse(empty.voted)
        XCTAssertFalse(pollsA.isLeading(pub, in: choice))

        // A and B vote: both get the same counts, each their own answer,
        // and a tie names both options in the lead.
        try await pollsA.answer(choice, option: pub, .yes)
        try await pollsB.answer(choice, option: club, .yes)
        await pollsA.settle()
        await pollsB.settle()
        let tallyA = try XCTUnwrap(pollsA.tally(of: choice))
        let tallyB = try XCTUnwrap(pollsB.tally(of: choice))
        let coreA = await a.core.pollTally(groupId: g, pollId: choice)
        XCTAssertEqual(tallyA, coreA)
        XCTAssertEqual(counts(tallyA), counts(tallyB))
        XCTAssertEqual(tallyA.voters, 2)
        XCTAssertTrue(tallyA.voted)
        for option in tallyA.options {
            XCTAssertEqual(option.yes + option.maybe + option.no, tallyA.voters, option.text)
        }
        XCTAssertEqual(tallyA.options.map(\.mine), [.yes, .no, .no])
        XCTAssertEqual(tallyB.options.map(\.mine), [.no, .yes, .no])
        XCTAssertEqual(pollsA.myAnswer(on: choice, option: pub), .yes)
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: club), .yes)
        XCTAssertEqual(Set(tallyA.leading), [pub, club])
        XCTAssertTrue(pollsA.isLeading(pub, in: choice))
        XCTAssertTrue(pollsA.isLeading(club, in: choice))
        XCTAssertFalse(pollsA.isLeading(home, in: choice))
        XCTAssertEqual(tallyA.options[0].yesVoters, [a.userId])
        XCTAssertEqual(tallyA.options[1].yesVoters, [b.userId])

        // Voting again changes the tally and not the voters.
        try await pollsB.answer(choice, option: pub, .yes)
        await pollsA.settle()
        let again = try XCTUnwrap(pollsA.tally(of: choice))
        XCTAssertEqual(again.voters, 2)
        XCTAssertEqual(again.options.map(\.yes), [2, 0, 0])
        XCTAssertEqual(again.leading, [pub])
        XCTAssertEqual(Set(again.options[0].yesVoters), [a.userId, b.userId])

        // The dates poll leads by yes, then by maybe.
        let slots = try XCTUnwrap(pollsA.tally(of: dates)).options.map(\.optionId)
        try await pollsA.answer(dates, option: slots[0], .yes)
        try await pollsA.answer(dates, option: slots[1], .yes)
        try await pollsB.answer(dates, option: slots[0], .maybe)
        try await pollsB.answer(dates, option: slots[1], .no)
        await pollsA.settle()
        let when = try XCTUnwrap(pollsA.tally(of: dates))
        XCTAssertEqual(counts(when), [[1, 1, 0], [1, 0, 1]])
        XCTAssertEqual(when.leading, [slots[0]])
        XCTAssertEqual(when.options[0].maybeVoters, [b.userId])
        XCTAssertEqual(when.options.map(\.mine), [.yes, .yes])
        XCTAssertEqual(when.options.map(\.slot), [50 * dayMs, 51 * dayMs])

        // `closed` follows the device's clock past `closes_at`; a closed
        // poll takes no more answers in the screen, nor does a viewer's.
        let closing = try await pollsA.createChoicePoll(question: "Tonight?", options: ["Yes", "No"], closesAt: Date(timeIntervalSince1970: Double(world.clock.nowMs() + hourMs) / 1000))
        let open = try XCTUnwrap(pollsA.snapshot[closing])
        XCTAssertFalse(pollsA.isClosed(open))
        XCTAssertTrue(pollsA.takesAnswers(open))
        let viewer = PollsModel(context: context(a, g, role: "viewer"))
        await viewer.load()
        XCTAssertFalse(viewer.takesAnswers(open))
        world.clock.advance(ms: 2 * hourMs)
        await pollsA.load()
        XCTAssertEqual(pollsA.tally(of: closing)?.closed, true)
        XCTAssertTrue(pollsA.isClosed(open))
        XCTAssertFalse(pollsA.takesAnswers(open))
    }

    func testF74Unread() async throws {
        let (a, b, g) = try await pair("Unread")
        let modelA = await appModel(a)
        let modelB = await appModel(b)
        func count(_ unread: GroupUnread, _ section: GroupSection) -> UInt32 { unread.sections.first { $0.section == section }?.count ?? 0 }

        // After joining nothing is unread on either phone: history is not news.
        XCTAssertEqual(modelA.groupRows.map(\.unread), [0])
        XCTAssertEqual(modelB.groupRows.map(\.unread), [0])

        // A posts and sends two messages: nothing unread on A, before and
        // after its sync; on B the groups list carries the core's count.
        let timelineA = TimelineModel(context: modelA.context(for: g))
        let chatA = ChatModel(context: modelA.context(for: g))
        let post = try await timelineA.post("News")
        _ = try await chatA.send("one")
        _ = try await chatA.send("two")
        await modelA.sync()
        XCTAssertEqual(modelA.groupRows.map(\.unread), [0])
        await modelB.sync()
        let fromCore = await b.core.unread(groupId: g)
        XCTAssertEqual(count(fromCore, .timeline), 1)
        XCTAssertEqual(count(fromCore, .chat), 2)
        XCTAssertEqual(modelB.unread[g], fromCore)
        XCTAssertEqual(modelB.groupRows.map(\.unread), [fromCore.total])
        let listed = await b.core.unreadCounts()
        XCTAssertEqual(listed.map(\.groupId), [g])

        // The group's screen opens on the timeline: that section is shown,
        // so it is seen; the chat still says two, on the bar and on the list.
        let screenB = GroupScreenModel(context: modelB.context(for: g))
        screenB.seen = { await modelB.refreshUnread() }
        await screenB.load()
        XCTAssertEqual(screenB.unreadCount(in: .timeline), 0)
        XCTAssertEqual(screenB.unreadCount(in: .chat), 2)
        XCTAssertEqual(screenB.unread?.total, 2)
        XCTAssertEqual(modelB.groupRows.map(\.unread), [2])
        // Showing the chat clears it, and that holds after a restart.
        await screenB.open(.chat)
        XCTAssertEqual(screenB.unreadCount(in: .chat), 0)
        XCTAssertEqual(modelB.groupRows.map(\.unread), [0])
        let restarted = world.restarted(b)
        let kept = await restarted.core.unread(groupId: g)
        XCTAssertEqual(kept.total, 0)

        // A comment under the post counts in the timeline; a reaction does not.
        _ = try await timelineA.comment(on: post, text: "And more")
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows.map(\.unread), [1])
        XCTAssertEqual(count(modelB.unread[g] ?? fromCore, .timeline), 1)
        _ = try await timelineA.react(to: post, emoji: "🎉")
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows.map(\.unread), [1])
        // A sync while the chat is on screen marks the chat, not the timeline.
        await screenB.load()
        XCTAssertEqual(screenB.unreadCount(in: .timeline), 1)

        // B's todo item ticked by A is unread in Lists on B and not on A.
        let listsB = ListsModel(context: modelB.context(for: g))
        let list = try await listsB.createList(title: "Shopping")
        let item = try await listsB.addItem(to: list, text: "milk")
        await screenB.markAllSeen()
        XCTAssertEqual(modelB.groupRows.map(\.unread), [0])
        let listsA = ListsModel(context: modelA.context(for: g))
        await listsA.settle()
        let screenA = GroupScreenModel(context: modelA.context(for: g))
        screenA.seen = { await modelA.refreshUnread() }
        await screenA.markAllSeen()
        try await listsA.toggle(item)
        XCTAssertEqual(modelA.groupRows.map(\.unread), [0])
        await modelB.sync()
        await screenB.load()
        XCTAssertEqual(screenB.unreadCount(in: .lists), 1)
        // Opening Lists shows it, and it is seen.
        await screenB.open(.lists)
        XCTAssertEqual(screenB.unread?.total, 0)

        // Leaving the group forgets the markers with it.
        let left = await modelB.leaveGroup(g)
        XCTAssertTrue(left)
        XCTAssertEqual(modelB.unread[g]?.total ?? 0, 0)
        XCTAssertEqual(modelB.groupRows, [])
    }

    func testF75MessageRetention() async throws {
        let (a, b, g) = try await pair("Retention")
        let modelA = await appModel(a)
        let modelB = await appModel(b)
        let chatA = ChatModel(context: modelA.context(for: g))
        let old = try await chatA.send("an old message")
        await modelB.sync()
        XCTAssertEqual(modelA.notices, [])

        // A day short of twelve months nothing happens, and nothing is said.
        world.clock.advance(ms: 364 * dayMs)
        let kept = try await chatA.send("a newer message")
        XCTAssertEqual(modelA.notices, [])
        XCTAssertEqual(chatA.messages.map(\.id), [old, kept])

        // Past twelve months the first phone to sync deletes what is older
        // than the group keeps, and says so with the report's count; the
        // other phone's sync has nothing to delete and says nothing.
        world.clock.advance(ms: 3 * dayMs)
        await modelA.sync()
        XCTAssertEqual(modelA.notices.map(\.text), ["1 message in Retention was older than the group keeps messages, and was deleted."])
        await chatA.load()
        XCTAssertEqual(chatA.messages.map(\.id), [kept])
        await modelB.sync()
        XCTAssertEqual(modelB.notices, [])
        let atB = await b.core.readObject(groupId: g, id: old)
        XCTAssertNil(atB)
        // Said once, and gone when dismissed.
        await modelA.sync()
        XCTAssertEqual(modelA.notices.count, 1)
        modelA.dismiss(modelA.notices[0])
        XCTAssertEqual(modelA.notices, [])
    }

    func testF76Export() async throws {
        let (userA, _, _) = world.users()
        let network = PhoneNetwork(to: world.server)
        let a = try await world.phone(userA, via: network)
        let g = try await newGroup(a, "Family")
        let h = try await newGroup(a, "Friends")
        _ = try await post(a, g, "written down")
        _ = try await a.core.sync()

        // The server unreachable, the core still makes the bundle; the
        // shell writes it to a file under the core's name, for the share sheet.
        network.down = true
        let bundle = try await a.core.exportGroup(groupId: g)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("f76-\(UUID().uuidString)", isDirectory: true)
        let file = try ExportedFile.write(bundle, in: directory)
        XCTAssertEqual(file.fileName, bundle.fileName)
        XCTAssertNotNil(file.fileName.range(of: "^deappje-.+-[0-9]{4}-[0-9]{2}-[0-9]{2}\\.zip$", options: .regularExpression), file.fileName)
        XCTAssertEqual(file.url.lastPathComponent, bundle.fileName)
        XCTAssertEqual(file.mimeType, "application/zip")
        XCTAssertEqual(file.groups, 1)
        XCTAssertEqual(file.objects, bundle.objects)
        let written = try Data(contentsOf: file.url)
        XCTAssertEqual(written, bundle.bytes, "handed on as the core made it")
        XCTAssertEqual(written.prefix(4), Data([0x50, 0x4B, 0x03, 0x04]), "a ZIP archive")
        // Everything: every group this phone holds a key of, in one file.
        let everything = try ExportedFile.write(await a.core.exportAll(), in: directory)
        XCTAssertEqual(everything.groups, 2)
        XCTAssertNotEqual(everything.url, file.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: everything.url.path))
        // Handed on, the copy is removed.
        file.remove()
        everything.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: everything.url.path))
        // A group this phone holds nothing of is refused, in words.
        let refused = await failure { try await a.core.exportGroup(groupId: TestDevice.user(404)) }
        XCTAssertEqual(refused?.kind, "no_key")
        XCTAssertEqual(ErrorText.describe(try XCTUnwrap(refused)), "This device has no key of this group yet.")
        _ = h
    }

    func testF79GroupsGone() async throws {
        let (a, b, g) = try await pair("Doomed")
        let other = try await newGroup(a, "Shrinking")
        try await addMember(a, b, other)
        _ = try await post(a, g, "the last word")
        try await syncAll(a, b)
        let store = MemoryPreferenceStore()
        let modelB = AppModel(core: b.core, browser: NoBrowser(), preferences: Preferences(store: store))
        await modelB.start()
        modelB.deactivated()
        XCTAssertEqual(Set(modelB.groupRows.map(\.id)), [g, other])
        XCTAssertEqual(modelB.gone, [])

        // The admin deletes one group and removes B from the other: B's
        // next sync is told both, and the phone tells its person, which
        // was deleted for everyone and which B was removed from.
        try await a.core.deleteGroup(groupId: g)
        try await a.core.removeMember(groupId: other, userId: b.userId)
        await modelB.sync()
        XCTAssertEqual(modelB.groupRows, [])
        XCTAssertEqual(Set(modelB.gone), [AppModel.GoneGroup(id: g, name: "Doomed", deleted: true), AppModel.GoneGroup(id: other, name: "Shrinking", deleted: false)])
        // The server's word deletes nothing on a device: B still holds the
        // group and can export it.
        let held = await b.core.listObjects(groupId: g)
        XCTAssertTrue(held.contains { $0.body.post?.text == "the last word" })
        let bundle = try await b.core.exportGroup(groupId: g)
        XCTAssertEqual(bundle.groups, 1)
        // The core says it once; the phone remembers it across a restart
        // until its person forgets the group.
        await modelB.sync()
        XCTAssertEqual(modelB.gone.count, 2)
        let again = AppModel(core: world.restarted(b).core, browser: NoBrowser(), preferences: Preferences(store: store))
        await again.start()
        again.deactivated()
        XCTAssertEqual(Set(again.gone.map(\.id)), [g, other])
        XCTAssertEqual(again.gone.first { $0.id == g }?.name, "Doomed")

        // Forgetting empties the phone of the group.
        let forgotten = await modelB.forget(g)
        XCTAssertTrue(forgotten)
        XCTAssertEqual(modelB.gone.map(\.id), [other])
        let after = await b.core.listObjects(groupId: g)
        XCTAssertEqual(after, [])
        XCTAssertEqual(b.storage.keys(prefix: "k/\(g)/"), [])
        let alsoForgotten = await modelB.forget(other)
        XCTAssertTrue(alsoForgotten)
        XCTAssertEqual(modelB.gone, [])
        XCTAssertEqual(Preferences(store: store).goneGroups.count, 0)

        // A group that is still the member's is not forgotten: the core
        // refuses, and the screen says so.
        let modelA = await appModel(a)
        XCTAssertEqual(modelA.groupRows.map(\.id), [other])
        let refused = await modelA.forget(other)
        XCTAssertFalse(refused)
        XCTAssertNotNil(modelA.lastError)
        XCTAssertEqual(modelA.groupRows.map(\.id), [other])
    }
}
