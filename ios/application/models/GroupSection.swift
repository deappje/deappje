import DeappjeCore
import Foundation
import Observation

/// The sections of a group are the core's `GroupSection`, the nine it
/// counts what is unread in, in the one order every shell shows them
/// (docs/01-deappje/07-shells.md, "Screen map"): on a phone a scrolling bar
/// under the group's title. Here: what each is called and drawn with.
extension GroupSection: @retroactive CaseIterable, @retroactive Identifiable {
    /// The sections in the order of the screen map.
    public static var allCases: [GroupSection] {
        [.timeline, .chat, .photos, .lists, .notes, .calendar, .polls, .money, .places]
    }

    public var id: String { name }

    /// The word the section goes by where it is written down (a launch
    /// argument): the core's own name for it.
    public var name: String {
        switch self {
        case .timeline: "timeline"
        case .chat: "chat"
        case .photos: "photos"
        case .lists: "lists"
        case .notes: "notes"
        case .calendar: "calendar"
        case .polls: "polls"
        case .money: "money"
        case .places: "places"
        }
    }

    /// The section a word names, if it names one.
    public init?(name: String) {
        guard let section = GroupSection.allCases.first(where: { $0.name == name }) else { return nil }
        self = section
    }

    /// The screen's name. The ninth is Map (round 26); the core still
    /// calls what it counts there `places`.
    public var title: String {
        switch self {
        case .timeline: "Timeline"
        case .chat: "Chat"
        case .photos: "Photos"
        case .lists: "Lists"
        case .notes: "Notes"
        case .calendar: "Calendar"
        case .polls: "Polls"
        case .money: "Money"
        case .places: "Map"
        }
    }

    /// The symbol beside the name.
    public var systemImage: String {
        switch self {
        case .timeline: "text.bubble"
        case .chat: "bubble.left.and.bubble.right"
        case .photos: "photo.on.rectangle"
        case .lists: "checklist"
        case .notes: "note.text"
        case .calendar: "calendar"
        case .polls: "chart.bar"
        case .money: "eurosign.circle"
        case .places: "map"
        }
    }
}

/// A group's screen: the sections in their fixed order, the one that is
/// open, and each section's model, kept for as long as the group is on
/// screen.
@MainActor
@Observable
public final class GroupScreenModel {
    public let context: GroupContext
    /// The sections the bar offers, in order.
    public let sections = GroupSection.allCases
    /// The section that is open.
    public private(set) var section: GroupSection = .timeline
    /// What is unread in the group, per section, as the core counts it.
    public private(set) var unread: GroupUnread?
    /// Called once a section was marked seen: the groups list's numbers
    /// are read again.
    public var seen: (@MainActor () async -> Void)?

    public let timeline: TimelineModel
    public let chat: ChatModel
    public let photos: PhotosModel
    public let lists: ListsModel
    public let notes: NotesModel
    public let calendar: CalendarModel
    public let polls: PollsModel
    public let money: MoneyModel
    public let places: PlacesModel

    public init(context: GroupContext, section: GroupSection = .timeline) {
        self.context = context
        self.section = section
        timeline = TimelineModel(context: context)
        chat = ChatModel(context: context)
        photos = PhotosModel(context: context)
        lists = ListsModel(context: context)
        notes = NotesModel(context: context)
        calendar = CalendarModel(context: context)
        polls = PollsModel(context: context)
        money = MoneyModel(context: context)
        places = PlacesModel(context: context)
    }

    /// The model a section's screen draws from.
    public func model(for section: GroupSection) -> SectionModel {
        switch section {
        case .timeline: timeline
        case .chat: chat
        case .photos: photos
        case .lists: lists
        case .notes: notes
        case .calendar: calendar
        case .polls: polls
        case .money: money
        case .places: places
        }
    }

    /// Opens a section: its list is read out of the core's store.
    public func open(_ section: GroupSection) async {
        self.section = section
        await load()
    }

    /// Reads the open section again (when it comes on screen, and after a
    /// sync). The section is shown, so the core is told it was seen; what
    /// is unread in the others is read again.
    public func load() async {
        await model(for: section).load()
        await context.core.markSeen(groupId: context.groupId, section: section)
        await readUnread()
    }

    /// How many things changed in a section since this device last looked.
    public func unreadCount(in section: GroupSection) -> UInt32 {
        unread?.sections.first { $0.section == section }?.count ?? 0
    }

    /// Marks the whole group seen.
    public func markAllSeen() async {
        await context.core.markSeen(groupId: context.groupId, section: nil)
        await readUnread()
    }

    private func readUnread() async {
        unread = await context.core.unread(groupId: context.groupId)
        await seen?()
    }
}
