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
    }
}
