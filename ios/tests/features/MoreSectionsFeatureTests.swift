import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Screens", the group's sections from Polls on
/// (docs/01-deappje/03-testing.md, F82 to F84): each scenario against the
/// model its screen draws from, over cores on the in-memory server.
@MainActor
final class MoreSectionsFeatureTests: XCTestCase {
    private let world = World(seed: 19)

    /// A and B in a group B joined, as two phones.
    private func pair(_ name: String) async throws -> (a: Phone, b: Phone, g: Uuid) {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, name)
        try await addMember(a, b, g)
        return (a, b, g)
    }

    func testF82Polls() async throws {
        let (a, b, g) = try await pair("Polls")
        let pollsA = PollsModel(context: context(a, g))
        let pollsB = PollsModel(context: context(b, g))

        // A choice poll and a dates poll.
        let choice = try await pollsA.createChoicePoll(question: "Where?", options: ["Pub", "Club", "Home"])
        a.clock.advance(ms: 1_000)
        let saturday = Date(timeIntervalSince1970: Double(50 * dayMs) / 1000)
        let sunday = Date(timeIntervalSince1970: Double(51 * dayMs) / 1000)
        let dates = try await pollsA.createDatesPoll(question: "When?", slots: [sunday, saturday], closesAt: Date(timeIntervalSince1970: Double(49 * dayMs) / 1000))
        await pollsB.settle()
        XCTAssertEqual(pollsB.polls.map(\.id), [dates, choice], "newest first")
        let where_ = try XCTUnwrap(pollsB.polls.last)
        let when = try XCTUnwrap(pollsB.polls.first)
        XCTAssertEqual(where_.body.poll?.kind, .choice)
        XCTAssertEqual(where_.body.poll?.multi, false)
        XCTAssertEqual(pollsB.options(of: where_).map(\.text), ["Pub", "Club", "Home"])
        XCTAssertEqual(when.body.poll?.kind, .dates)
        XCTAssertEqual(pollsB.options(of: when).map(\.slot), [50 * dayMs, 51 * dayMs], "the slots in order")
        XCTAssertEqual(when.body.poll?.closesAt, 49 * dayMs)
        let (pub, club) = (pollsB.options(of: where_)[0].id, pollsB.options(of: where_)[1].id)
        let (day1, day2) = (pollsB.options(of: when)[0].id, pollsB.options(of: when)[1].id)

        // Voting shows one's own answer.
        XCTAssertNil(pollsB.myVote(on: choice))
        XCTAssertNil(pollsB.myAnswer(on: choice, option: pub))
        try await pollsB.answer(choice, option: pub, .yes)
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: pub), .yes)
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: club), .no, "one who voted and did not pick an option said no to it, by the core's tally")
        let first = try XCTUnwrap(pollsB.myVote(on: choice))
        XCTAssertEqual(pollsB.votes(on: choice).map(\.id), [first.id])

        // Voting again changes it and adds none: one answer in a poll that
        // takes one, in the same vote.
        try await pollsB.answer(choice, option: club, .yes)
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: club), .yes)
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: pub), .no)
        XCTAssertEqual(pollsB.votes(on: choice).map(\.id), [first.id])
        XCTAssertEqual(pollsB.myVote(on: choice)?.body.vote?.answers, [Answer(optionId: club, answer: .yes)])
        await pollsA.settle()
        XCTAssertEqual(pollsA.votes(on: choice).map(\.author), [b.userId])
        XCTAssertNil(pollsA.myVote(on: choice), "another member's vote is not one's own")

        // Another member's vote is another vote; each sees their own answer.
        try await pollsA.answer(choice, option: pub, .yes)
        XCTAssertEqual(pollsA.myAnswer(on: choice, option: pub), .yes)
        XCTAssertEqual(pollsA.votes(on: choice).count, 2)
        await pollsB.settle()
        XCTAssertEqual(pollsB.votes(on: choice).count, 2)
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: club), .yes)

        // A dates poll takes an answer per slot: yes, maybe, no, or none.
        try await pollsB.answer(dates, option: day1, .yes)
        try await pollsB.answer(dates, option: day2, .maybe)
        XCTAssertEqual(pollsB.myAnswer(on: dates, option: day1), .yes)
        XCTAssertEqual(pollsB.myAnswer(on: dates, option: day2), .maybe)
        try await pollsB.answer(dates, option: day1, .no)
        XCTAssertEqual(pollsB.myAnswer(on: dates, option: day1), .no)
        XCTAssertEqual(pollsB.myAnswer(on: dates, option: day2), .maybe)
        try await pollsB.answer(dates, option: day2, nil)
        XCTAssertEqual(pollsB.myAnswer(on: dates, option: day2), .no, "an answer taken off is no answer, which the tally counts as no")
        XCTAssertEqual(pollsB.votes(on: dates).count, 1)
        await pollsA.settle()
        XCTAssertEqual(pollsA.votes(on: dates).first?.body.vote?.answers, [Answer(optionId: day1, answer: .no)])

        // The dates poll closed long ago by its own clock; the choice poll never does.
        XCTAssertTrue(pollsA.isClosed(try XCTUnwrap(pollsA.polls.first)))
        XCTAssertFalse(pollsA.isClosed(try XCTUnwrap(pollsA.polls.last)))

        // An option added beside a vote changes neither; a deleted poll
        // takes its votes.
        try await pollsA.addOption(to: choice, text: "The park")
        await pollsB.settle()
        XCTAssertEqual(pollsB.options(of: try XCTUnwrap(pollsB.polls.last)).map(\.text), ["Pub", "Club", "Home", "The park"])
        XCTAssertEqual(pollsB.myAnswer(on: choice, option: club), .yes)
        try await pollsA.delete(choice)
        await pollsB.settle()
        XCTAssertEqual(pollsB.polls.map(\.id), [dates])
        XCTAssertEqual(pollsB.snapshot.all(.vote).count, 1)
    }

    func testF83Money() async throws {
        let (a, b, g) = try await pair("Money")
        let moneyA = MoneyModel(context: context(a, g))
        let moneyB = MoneyModel(context: context(b, g))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        moneyA.calendar = utc
        moneyB.calendar = utc
        let (userA, userB) = (a.userId, b.userId)
        func day(_ n: Int64) -> Date { Date(timeIntervalSince1970: Double(n * dayMs) / 1000) }

        // The pools with the general pool first, however late it is made.
        await moneyA.load()
        XCTAssertEqual(moneyA.pools, [])
        let trip = try await moneyA.createPool(title: "Ski trip")
        a.clock.advance(ms: 1_000)
        try await moneyA.ensureGeneralPool()
        XCTAssertEqual(moneyA.pools.map(MoneyModel.title(of:)), ["General", "Ski trip"])
        XCTAssertEqual(moneyA.pools.first?.id, moneyA.generalPoolId)
        // The one general pool: asked for again, on either phone, it is the same.
        try await moneyA.ensureGeneralPool()
        await moneyB.settle()
        try await moneyB.ensureGeneralPool()
        XCTAssertEqual(moneyB.pools.map(\.id), [moneyA.generalPoolId, trip])
        XCTAssertEqual(moneyB.pools.first?.author, userA)
        let general = moneyA.generalPoolId

        // An expense in each split, as it was entered.
        let both = [Participant(userId: userA, share: 0), Participant(userId: userB, share: 0)]
        let dinner = try await moneyA.addExpense(to: general, ExpenseDraft(description: "Dinner", amount: 3000, paidBy: userA, participants: both, split: .equal, date: day(100)))
        let taxi = try await moneyA.addExpense(
            to: general, ExpenseDraft(description: "Taxi", amount: 2400, paidBy: userB, participants: [Participant(userId: userA, share: 1), Participant(userId: userB, share: 2)], split: .weights, date: day(101))
        )
        let rooms = try await moneyB.addExpense(
            to: general, ExpenseDraft(description: "Rooms", amount: 9000, paidBy: userB, participants: [Participant(userId: userA, share: 4000), Participant(userId: userB, share: 5000)], split: .exact, date: day(102))
        )
        await moneyA.settle()
        await moneyB.settle()
        for money in [moneyA, moneyB] {
            // The latest day first.
            XCTAssertEqual(money.expenses(in: general).map(\.id), [rooms, taxi, dinner])
            XCTAssertEqual(money.expenses(in: general).compactMap { $0.body.expense?.split }, [.exact, .weights, .equal])
            XCTAssertEqual(money.expenses(in: trip), [])
        }
        XCTAssertEqual(moneyB.snapshot[dinner]?.body.expense, Expense(amount: 3000, currency: "EUR", paidBy: userA, participants: both, split: .equal, kind: .expense, description: "Dinner", date: 100 * dayMs))
        XCTAssertEqual(moneyB.snapshot[taxi]?.body.expense?.participants.map(\.share), [1, 2])
        XCTAssertEqual(moneyA.snapshot[rooms]?.body.expense?.participants.map(\.share), [4000, 5000])
        // What does not hold together is the core's to refuse, and the
        // form shows its sentence; nothing is written.
        do {
            _ = try await moneyA.addExpense(to: general, ExpenseDraft(description: "Short", amount: 9000, paidBy: userA, participants: [Participant(userId: userA, share: 4000), Participant(userId: userB, share: 4000)], split: .exact, date: day(103)))
            XCTFail("exact shares that do not sum to the amount were written")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "invalid")
        }
        XCTAssertEqual(moneyA.lastError, "The exact shares do not sum to the amount.")
        XCTAssertEqual(moneyA.expenses(in: general).count, 3)

        // An expense is edited through its form, by any member.
        var more = ExpenseDraft(try XCTUnwrap(moneyB.snapshot[dinner]?.body.expense))
        XCTAssertEqual(more.date, day(100))
        more.amount = 3600
        more.description = "Dinner and drinks"
        try await moneyB.updateExpense(dinner, more)
        XCTAssertNil(moneyB.lastError)
        await moneyA.settle()
        XCTAssertEqual(moneyA.snapshot[dinner]?.body.expense?.amount, 3600)
        XCTAssertEqual(moneyA.snapshot[dinner]?.body.expense?.participants, both)
        XCTAssertTrue(moneyA.canEdit(try XCTUnwrap(moneyA.snapshot[dinner])))

        // A settlement; an edit of a settlement is not offered, and its
        // delete is the undo.
        let paid = try await moneyB.addSettlement(to: general, from: userB, to: userA, amount: 1500, date: day(104))
        await moneyA.settle()
        XCTAssertEqual(moneyA.settlements(in: general).map(\.id), [paid])
        let settlement = try XCTUnwrap(moneyA.settlements(in: general).first)
        XCTAssertEqual(settlement.body.settlement, Settlement(from: userB, to: userA, amount: 1500, currency: "EUR", date: 104 * dayMs))
        XCTAssertFalse(moneyA.canEdit(settlement))
        XCTAssertFalse(moneyB.canEdit(settlement), "not by the member who wrote it either")
        XCTAssertEqual(moneyA.expenses(in: general).count, 3, "a settlement is no expense")
        try await moneyA.delete(paid)
        await moneyB.settle()
        XCTAssertEqual(moneyB.settlements(in: general), [])

        // A ticket: an equal split whatever the form said, with a share and
        // a file per person.
        let concert = try await moneyA.addExpense(to: trip, ExpenseDraft(description: "Concert", amount: 9000, paidBy: userA, participants: [Participant(userId: userA, share: 3), Participant(userId: userB, share: 1)], split: .weights, kind: .ticket, date: day(110)))
        XCTAssertEqual(moneyA.snapshot[concert]?.body.expense?.split, .equal)
        XCTAssertEqual(moneyA.snapshot[concert]?.body.expense?.participants, both)
        let pdf = Data("%PDF-1.7 a ticket".utf8)
        let mine = try await moneyA.addShare(to: concert, holder: userA, file: TicketFile(bytes: pdf, name: "concert.pdf", mediaType: "application/pdf"))
        let theirs = try await moneyA.addShare(to: concert, holder: userB)
        let cousin = try await moneyA.addShare(to: concert, holder: nil, name: "Bob's cousin")
        XCTAssertEqual(moneyA.shares(of: concert).map(\.id), [mine, theirs, cousin])
        XCTAssertEqual(moneyA.shares(of: concert).map(moneyA.holder), ["You", String(userB.prefix(8)), "Bob's cousin"])
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(mine)/file"))
        await moneyB.settle()
        let downloaded = try await moneyB.file(of: mine)
        XCTAssertEqual(downloaded, pdf)
        let none = try await moneyB.file(of: theirs)
        XCTAssertNil(none)
        // The file arrives later; the share is handed on, and used at the gate.
        try await moneyA.attachFile(to: theirs, TicketFile(bytes: Data("%PDF-1.7 another".utf8), name: "/Users/anna/Downloads/bob.pdf", mediaType: "application/pdf"))
        await moneyB.settle()
        let arrived = try await moneyB.file(of: theirs)
        XCTAssertEqual(arrived, Data("%PDF-1.7 another".utf8))
        // The reference says what the file is called and what kind it is
        // (its name only, never the folder it came from): the phone that
        // opens it goes by that, not by guessing from the bytes.
        let reference = try XCTUnwrap(moneyB.snapshot[theirs]?.body.ticketShare?.file)
        XCTAssertEqual(reference.name, "bob.pdf")
        XCTAssertEqual(reference.mediaType, "application/pdf")
        XCTAssertEqual(TicketFile.openingName(for: reference, fallback: "ticket"), "bob.pdf")
        var nameless = reference
        nameless.name = ""
        XCTAssertEqual(TicketFile.openingName(for: nameless, fallback: "ticket"), "ticket.pdf")
        try await moneyB.transfer(cousin, to: userB)
        try await moneyB.setStatus(of: theirs, .used)
        await moneyA.settle()
        XCTAssertEqual(moneyA.snapshot[cousin]?.body.ticketShare, TicketShare(holderUserId: userB, holderName: "", status: .held, file: nil))
        XCTAssertEqual(moneyA.snapshot[concert]?.body.expense?.participants, both, "a plus-one took no part in the expense: nobody to swap")
        XCTAssertEqual(moneyA.snapshot[theirs]?.body.ticketShare?.status, .used)
        XCTAssertNotNil(moneyA.snapshot[theirs]?.body.ticketShare?.file, "a status change keeps the file")

        // A pool is renamed and put away; the general pool stays first.
        try await moneyB.rename(trip, title: "Ski trip 2027")
        try await moneyB.setArchived(trip, true)
        await moneyA.settle()
        XCTAssertEqual(moneyA.pools.map(MoneyModel.title(of:)), ["General", "Ski trip 2027"])
        XCTAssertEqual(moneyA.pools.last?.body.expensePool?.archived, true)

        // The tickets a member holds are fetched at once and kept on their
        // phone, so the gate needs no network: B's own, not A's.
        await moneyB.settle()
        let ticketOfB = try XCTUnwrap(moneyB.snapshot[theirs])
        XCTAssertFalse(moneyB.isPinned(ticketOfB))
        await moneyB.pinOwnTickets()
        XCTAssertTrue(moneyB.isPinned(ticketOfB))
        XCTAssertFalse(moneyB.isPinned(try XCTUnwrap(moneyB.snapshot[mine])))
        XCTAssertEqual(moneyB.context.pinned.keys(prefix: "\(g)/").count, 1)
        // The app does the same after every sync that changed the group.
        let modelA = await appModel(a)
        XCTAssertEqual(modelA.pinned.keys(prefix: "\(g)/").count, 1, "A's own ticket, and no one else's")
        // A share handed on is let go of.
        try await moneyB.transfer(theirs, to: nil, name: "Bob's sister")
        await moneyB.pinOwnTickets()
        XCTAssertEqual(moneyB.context.pinned.keys(prefix: "\(g)/"), [])

        // A ticket handed from one who took part in the expense to a member
        // who did not swaps that participant: the ticket and what is owed
        // for it go together. Handed back, it swaps back.
        let (userC, _, _) = world.users()
        let c = try await world.phone(userC)
        try await addMember(a, c, g)
        let show = try await moneyA.addExpense(to: trip, ExpenseDraft(description: "Show", amount: 4000, paidBy: userA, participants: both, kind: .ticket, date: day(111)))
        let seat = try await moneyA.addShare(to: show, holder: userB)
        try await moneyA.transfer(seat, to: userC)
        XCTAssertEqual(moneyA.snapshot[seat]?.body.ticketShare?.holderUserId, userC)
        XCTAssertEqual(moneyA.snapshot[show]?.body.expense?.participants.map(\.userId), [userA, userC])
        await moneyB.settle()
        XCTAssertEqual(moneyB.snapshot[show]?.body.expense?.participants.map(\.userId), [userA, userC])
        // To one who takes part already, only the holder changes.
        try await moneyA.transfer(seat, to: userA)
        XCTAssertEqual(moneyA.snapshot[show]?.body.expense?.participants.map(\.userId), [userA, userC])
        XCTAssertEqual(moneyA.snapshot[seat]?.body.ticketShare?.holderUserId, userA)

        // Amounts as a person reads and types them; the core keeps minor units.
        let dutch = Locale(identifier: "nl_NL")
        let american = Locale(identifier: "en_US")
        XCTAssertEqual(MoneyText.minorUnits("12,50", "EUR", locale: dutch), 1250)
        XCTAssertEqual(MoneyText.minorUnits("12", "EUR", locale: dutch), 1200)
        XCTAssertEqual(MoneyText.minorUnits("1500", "JPY", locale: dutch), 1500)
        XCTAssertNil(MoneyText.minorUnits("twelve", "EUR", locale: dutch))
        XCTAssertNil(MoneyText.minorUnits("", "EUR", locale: dutch))
        XCTAssertNil(MoneyText.minorUnits("-5", "EUR", locale: dutch))
        // A point is a decimal separator on a phone that writes a comma,
        // and the other way round: twelve and a half, never 1250.
        XCTAssertEqual(MoneyText.minorUnits("12.50", "EUR", locale: dutch), 1250)
        XCTAssertEqual(MoneyText.minorUnits("12,50", "EUR", locale: american), 1250)
        XCTAssertEqual(MoneyText.minorUnits("0.5", "EUR", locale: dutch), 50)
        XCTAssertEqual(MoneyText.minorUnits("1.234,56", "EUR", locale: dutch), 123_456)
        XCTAssertEqual(MoneyText.minorUnits("1,234.56", "EUR", locale: american), 123_456)
        XCTAssertEqual(MoneyText.minorUnits("1 234,56", "EUR", locale: dutch), 123_456)
        XCTAssertEqual(MoneyText.minorUnits("1.234.567", "EUR", locale: dutch), 123_456_700)
        // Only what can be read both ways goes by the phone's own rules.
        XCTAssertEqual(MoneyText.minorUnits("1.234", "EUR", locale: dutch), 123_400)
        XCTAssertEqual(MoneyText.minorUnits("1,234", "EUR", locale: american), 123_400)
        XCTAssertEqual(MoneyText.minorUnits("1.234", "EUR", locale: american), 123)
        XCTAssertEqual(MoneyText.plain(1250, "EUR", locale: dutch), "12,50")
        XCTAssertEqual(MoneyText.format(3600, "EUR", locale: Locale(identifier: "en_US")), "€36.00")

        // The kept copy opens when the server would give nothing: B holds
        // a ticket again, pins it, and is then removed from the group.
        await moneyA.settle()
        try await moneyA.transfer(theirs, to: userB)
        await moneyB.settle()
        await moneyB.pinOwnTickets()
        XCTAssertTrue(moneyB.isPinned(try XCTUnwrap(moneyB.snapshot[theirs])))
        try await a.core.removeMember(groupId: g, userId: userB)
        let refused = await failure { try await b.core.downloadFile(groupId: g, objectId: theirs, file: try XCTUnwrap(ticketOfB.body.ticketShare?.file)) }
        XCTAssertEqual(refused?.code, "permission_denied")
        let atTheGate = try await moneyB.file(of: theirs)
        XCTAssertEqual(atTheGate, Data("%PDF-1.7 another".utf8))
    }

    func testF84Places() async throws {
        let (a, b, g) = try await pair("Places")
        let placesA = PlacesModel(context: context(a, g))
        let placesB = PlacesModel(context: context(b, g))
        func names(_ places: PlacesModel) -> [[String]] { places.byCategory.map { $0.venues.compactMap { $0.body.venue?.name } } }

        // Venues by category: the categories in their fixed order, only
        // those with a venue, each category's venues by name.
        let pub = try await placesA.addVenue(name: "The Pub", category: .pub, address: "1 High Street", url: "https://pub.example", notes: "Quiet on Mondays")
        _ = try await placesA.addVenue(name: "Zebra", category: .bar)
        _ = try await placesA.addVenue(name: "alto", category: .bar)
        _ = try await placesA.addVenue(name: "The bakery", category: .other)
        XCTAssertEqual(placesA.byCategory.map(\.category), [.bar, .pub, .other])
        XCTAssertEqual(placesA.byCategory.map { PlacesModel.title(of: $0.category) }, ["Bars", "Pubs", "Other places"])
        XCTAssertEqual(names(placesA), [["alto", "Zebra"], ["The Pub"], ["The bakery"]])
        await placesB.settle()
        XCTAssertEqual(names(placesB), names(placesA))
        XCTAssertEqual(placesB.snapshot[pub]?.body.venue, Venue(name: "The Pub", category: .pub, address: "1 High Street", geo: nil, url: "https://pub.example", notes: "Quiet on Mondays"))

        // Adding one shows it, in its category, on both phones.
        let noodles = try await placesB.addVenue(name: "Noodles", category: .restaurant, notes: "Cash only")
        XCTAssertEqual(placesB.byCategory.map(\.category), [.bar, .pub, .restaurant, .other])
        XCTAssertEqual(names(placesB)[2], ["Noodles"])
        await placesA.settle()
        XCTAssertEqual(names(placesA), [["alto", "Zebra"], ["The Pub"], ["Noodles"], ["The bakery"]])
        // A venue needs a name: the core says so and nothing is added.
        do {
            _ = try await placesA.addVenue(name: "", category: .club)
            XCTFail("a venue without a name was added")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "invalid")
        }
        XCTAssertEqual(placesA.lastError, "The venue needs a name.")
        XCTAssertEqual(placesA.venues.count, 5)

        // A comment and a reaction under it.
        _ = try await placesA.comment(on: noodles, text: "The dumplings!")
        _ = try await placesA.react(to: noodles, emoji: "🍜")
        _ = try await placesB.react(to: noodles, emoji: "👍")
        await placesA.settle()
        await placesB.settle()
        for places in [placesA, placesB] {
            XCTAssertEqual(places.comments(of: noodles).map { $0.body.comment?.text }, ["The dumplings!"])
            XCTAssertEqual(Set(places.reactions(of: noodles).compactMap { $0.body.reaction?.emoji }), ["🍜", "👍"])
            XCTAssertEqual(places.comments(of: pub), [])
        }
        XCTAssertEqual(placesA.myReaction(on: noodles)?.body.reaction?.emoji, "🍜")
        XCTAssertEqual(placesB.myReaction(on: noodles)?.body.reaction?.emoji, "👍")

        // An edit moves a venue to its new category. Its position is typed
        // as coordinates until there is a map to pick it on: both numbers,
        // or neither; whether they are on the map is the core's to say.
        let typed = PlacesModel.position(latitude: "52,37", longitude: " 4.9 ")
        XCTAssertEqual(try typed.get(), Geo(lat: 52.37, lng: 4.9))
        XCTAssertEqual(try PlacesModel.position(latitude: "", longitude: " ").get(), nil)
        XCTAssertThrowsError(try PlacesModel.position(latitude: "52.37", longitude: "").get()) { error in
            XCTAssertEqual(error as? FormProblem, FormProblem("Give both a latitude and a longitude, as numbers, or neither."))
        }
        XCTAssertThrowsError(try PlacesModel.position(latitude: "north", longitude: "4.9").get())
        XCTAssertThrowsError(try PlacesModel.position(latitude: "1.234,5", longitude: "4.9").get())
        try await placesA.update(pub, name: "The Pub", category: .bar, address: "1 High Street", url: "https://pub.example", notes: "Loud on Fridays", geo: try typed.get())
        await placesB.settle()
        XCTAssertEqual(names(placesB), [["alto", "The Pub", "Zebra"], ["Noodles"], ["The bakery"]])
        XCTAssertEqual(placesB.snapshot[pub]?.body.venue?.geo, Geo(lat: 52.37, lng: 4.9))
        XCTAssertEqual(placesB.snapshot[pub]?.body.venue?.notes, "Loud on Fridays")
        let shown = PlacesModel.text(of: Geo(lat: 52.37, lng: 4.9))
        XCTAssertEqual([shown.latitude, shown.longitude], ["52.37", "4.9"])
        // Off the map, the core says so and nothing changes; cleared, the
        // venue has no position again.
        do {
            try await placesA.update(pub, name: "The Pub", category: .bar, address: "", url: "", notes: "", geo: Geo(lat: 91, lng: 0))
            XCTFail("a position off the map was written")
        } catch {
            XCTAssertEqual((error as? CoreError)?.kind, "invalid")
        }
        XCTAssertEqual(placesA.lastError, "The position is off the map.")
        XCTAssertEqual(placesA.snapshot[pub]?.body.venue?.geo, Geo(lat: 52.37, lng: 4.9))
        let somewhere = try await placesA.addVenue(name: "Somewhere", category: .other, geo: Geo(lat: -33.9, lng: 18.4))
        try await placesA.update(somewhere, name: "Somewhere", category: .other, address: "", url: "", notes: "", geo: nil)
        XCTAssertNil(placesA.snapshot[somewhere]?.body.venue?.geo)
        try await placesA.delete(somewhere)
        await placesB.settle()

        // A venue's delete takes what was said under it.
        try await placesB.delete(noodles)
        await placesA.settle()
        XCTAssertEqual(placesA.byCategory.map(\.category), [.bar, .other])
        XCTAssertEqual(placesA.snapshot.all(.comment), [])
        XCTAssertEqual(placesA.snapshot.all(.reaction), [])
    }
}
