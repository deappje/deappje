import DeappjeCore
import Foundation
import Observation

/// The sections of a group, in the one order every shell shows them
/// (docs/01-deappje/07-shells.md, "Screen map"): on a phone a scrolling bar
/// under the group's title.
public enum GroupSection: String, CaseIterable, Identifiable, Sendable {
    case timeline, chat, photos, lists, notes, calendar, polls, money, places

    public var id: String { rawValue }

    /// The screen's name.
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
        case .places: "Places"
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
        case .places: "mappin.and.ellipse"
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

    /// Reads the open section again (after a sync).
    public func load() async {
        await model(for: section).load()
    }
}
