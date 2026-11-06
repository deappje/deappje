import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport

extension PreviewSeed {
    /// Something in every section after the timeline; grows with the screens.
    @MainActor
    static func seedSections(_ world: World, me: Phone, other: Phone, g: Uuid, mine: GroupContext, theirs: GroupContext, pictures: [PreparedImage]) async throws {
        let minute: Int64 = 60 * 1000

        // Chat.
        let chatA = ChatModel(context: mine)
        let chatB = ChatModel(context: theirs)
        let first = try await chatA.send("Anyone up for dinner on Friday? I can book the place on the corner if we are six or fewer.")
        world.clock.advance(ms: 3 * minute)
        await chatB.settle()
        let reply = try await chatB.send("Count me in", replyTo: first)
        world.clock.advance(ms: 2 * minute)
        _ = try await chatB.send("This is where we sat last time", photos: [pictures[0]])
        await chatA.settle()
        world.clock.advance(ms: minute)
        _ = try await chatA.send("Six then", replyTo: reply)

        // Photos.
        let photosA = PhotosModel(context: mine)
        let summer = try await photosA.createAlbum(title: "Summer at the lake")
        var added: [Uuid] = []
        for (index, picture) in (pictures + pictures).enumerated() {
            added.append(try await photosA.addPhoto(picture, to: summer, caption: index == 0 ? "The first evening" : ""))
        }
        try await photosA.setCover(of: summer, to: added[1])
        _ = try await photosA.comment(on: added[0], text: "Best day of the year")
        world.clock.advance(ms: minute)
        _ = try await photosA.createAlbum(title: "Winter")

        // Lists.
        let listsA = ListsModel(context: mine)
        let shopping = try await listsA.createList(title: "Shopping")
        _ = try await listsA.addItem(to: shopping, text: "Charcoal")
        let bread = try await listsA.addItem(to: shopping, text: "Bread", assignee: other.userId, due: world.clock.nowMs() + 2 * dayMs)
        _ = try await listsA.addItem(to: shopping, text: "Something to drink", assignee: me.userId)
        try await listsA.toggle(bread)
        let packing = try await listsA.createList(title: "Packing")
        _ = try await listsA.addItem(to: packing, text: "Tent")

        // Notes.
        let notesA = NotesModel(context: mine)
        let plan = try await notesA.createNote(title: "Plan for Saturday")
        let editor = notesA.editor(for: plan)
        await editor.open()
        editor.text = "Leave at nine.\nBob drives, Anna brings the charcoal.\n\nBack before dark."
        try await editor.save()
        _ = try await notesA.createNote(title: "Addresses")

        // Calendar.
        let calendarA = CalendarModel(context: mine)
        let today = Calendar.current.startOfDay(for: Date())
        func day(_ offset: Int, _ hour: Int) -> Date {
            (Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today).addingTimeInterval(Double(hour) * 3600)
        }
        _ = try await calendarA.create(EventDraft(title: "Dinner", starts: day(2, 19), ends: day(2, 22), location: "The place on the corner"))
        _ = try await calendarA.create(EventDraft(title: "The lake", starts: day(3, 0), ends: day(4, 0), allDay: true))
        _ = try await calendarA.create(EventDraft(title: "Breakfast at Bob's", starts: day(3, 9), ends: day(3, 10)))
        _ = try await calendarA.create(EventDraft(title: "Mum's birthday", starts: day(9, 0), ends: day(9, 0), allDay: true, yearly: true))

        // Polls.
        let pollsA = PollsModel(context: mine)
        let pollsB = PollsModel(context: theirs)
        let where_ = try await pollsA.createChoicePoll(question: "Where do we eat on Friday?", options: ["The place on the corner", "Bob's", "Somewhere new"])
        world.clock.advance(ms: minute)
        let when = try await pollsA.createDatesPoll(question: "When do we go skiing?", slots: [day(20, 9), day(27, 9), day(34, 9)], closesAt: day(10, 12))
        await pollsB.settle()
        if let poll = pollsB.polls.first(where: { $0.id == where_ }), let option = pollsB.options(of: poll).first {
            try await pollsB.answer(where_, option: option.id, .yes)
        }
        await pollsA.settle()
        if let poll = pollsA.polls.first(where: { $0.id == where_ }) {
            try await pollsA.answer(where_, option: pollsA.options(of: poll)[1].id, .yes)
        }
        if let poll = pollsA.polls.first(where: { $0.id == when }) {
            try await pollsA.answer(when, option: pollsA.options(of: poll)[0].id, .yes)
            try await pollsA.answer(when, option: pollsA.options(of: poll)[1].id, .maybe)
        }

        // Money.
        let moneyA = MoneyModel(context: mine)
        try await moneyA.ensureGeneralPool()
        await moneyA.loadMembers()
        let general = moneyA.generalPoolId
        let both = [Participant(userId: me.userId, share: 0), Participant(userId: other.userId, share: 0)]
        _ = try await moneyA.addExpense(to: general, ExpenseDraft(description: "Dinner", amount: 6450, paidBy: me.userId, participants: both, date: day(-3, 0)))
        _ = try await moneyA.addExpense(
            to: general, ExpenseDraft(description: "Taxi home", amount: 2400, paidBy: other.userId, participants: [Participant(userId: me.userId, share: 1), Participant(userId: other.userId, share: 2)], split: .weights, date: day(-3, 0))
        )
        _ = try await moneyA.addExpense(
            to: general, ExpenseDraft(description: "Rooms", amount: 18000, paidBy: other.userId, participants: [Participant(userId: me.userId, share: 8000), Participant(userId: other.userId, share: 10000)], split: .exact, date: day(-1, 0))
        )
        _ = try await moneyA.addSettlement(to: general, from: other.userId, to: me.userId, amount: 1500, date: day(-1, 0))
        let trip = try await moneyA.createPool(title: "Ski trip")
        let concert = try await moneyA.addExpense(to: trip, ExpenseDraft(description: "Concert", amount: 9000, paidBy: me.userId, participants: both, kind: .ticket, date: day(-2, 0)))
        _ = try await moneyA.addShare(to: concert, holder: me.userId, file: TicketFile(bytes: Data("%PDF-1.4\n".utf8), name: "concert.pdf", mediaType: "application/pdf"))
        _ = try await moneyA.addShare(to: concert, holder: other.userId)
        _ = try await moneyA.addShare(to: concert, holder: nil, name: "Bob's cousin")

        // Places.
        let placesA = PlacesModel(context: mine)
        let corner = try await placesA.addVenue(name: "The place on the corner", category: .restaurant, address: "Hoofdstraat 1", url: "https://corner.example", notes: "Book ahead on Fridays. The back room fits ten.")
        _ = try await placesA.addVenue(name: "De Kroeg", category: .pub, address: "Marktplein 4")
        _ = try await placesA.addVenue(name: "Bar Alto", category: .bar)
        _ = try await placesA.comment(on: corner, text: "Get the fish")
        _ = try await placesA.react(to: corner, emoji: "👍")
    }
}
