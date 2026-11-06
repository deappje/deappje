import DeappjeCore
import Foundation
import Observation

/// Where a timeline entry leads: what it is about.
public enum TimelineTarget: Equatable, Sendable {
    /// Nowhere: a post is all there on the timeline.
    case none
    /// A section of the group, opened.
    case section(GroupSection)
    /// An album's page.
    case album(Uuid)
    /// A photo's page.
    case photo(Uuid)
    /// A note in the editor.
    case note(Uuid)
    /// A pool's page.
    case pool(Uuid)
    /// A recommendation's page.
    case venue(Uuid)
    /// A subgroup's own screen: the entry happened there.
    case group(Uuid)
}

/// One group's timeline as the core projects it (`timeline()`): its posts,
/// each with its photos, comments and reactions, interleaved with
/// everything else that happened, folded by the core into one line per
/// author, kind and parent within an hour, newest first; a subgroup's
/// entries among them on a device that holds both. The model says each
/// entry in words and where it leads; what happened, how many and in what
/// order are the core's.
@MainActor
@Observable
public final class TimelineModel: SectionModel {
    /// Posts with what hangs under them, and what an activity line names: no message, no list item, no note update, no vote is opened for it.
    public override var kinds: [ObjectKind] {
        [.post, .photo, .comment, .reaction, .album, .todoList, .note, .expensePool, .expense, .event, .poll, .venue]
    }

    /// How many entries a page is.
    public var pageSize: UInt32 = 50 {
        didSet { shown = pageSize }
    }

    /// The entries shown, newest first: as the core answered them.
    public private(set) var entries: [TimelineEntry] = []
    /// Whether the core has more entries than are shown.
    public private(set) var hasMore = false
    /// The kinds of entry shown; none named is every kind.
    public var shownKinds: [TimelineKind] = []
    /// What this device holds of the subgroups whose entries are shown.
    public private(set) var subgroups: [Uuid: GroupSnapshot] = [:]
    private var shown: UInt32 = 50

    /// Reads the group, then the timeline's first pages out of the core.
    public override func load() async {
        await super.load()
        // One more than is shown says whether there is more.
        let page = await core.timeline(groupId: groupId, kinds: shownKinds, offset: 0, limit: shown + 1)
        hasMore = page.count > Int(shown)
        entries = Array(page.prefix(Int(shown)))
        var held: [Uuid: GroupSnapshot] = [:]
        for id in Set(entries.map(\.groupId)) where id != groupId {
            held[id] = GroupSnapshot(objects: (try? await core.listObjectsOf(groupId: id, objectTypes: (kinds + [.memberProfile, .groupProfile]).map(\.typeName), parentId: nil)) ?? [])
        }
        subgroups = held
    }

    /// Shows one more page.
    public func loadMore() async {
        shown += pageSize
        await load()
    }

    /// Shows only the kinds named (none: every kind), from the top.
    public func show(_ kinds: [TimelineKind]) async {
        shownKinds = kinds
        shown = pageSize
        await load()
    }

    /// What this device holds of the group an entry happened in.
    public func objects(of entry: TimelineEntry) -> GroupSnapshot {
        entry.groupId == groupId ? snapshot : (subgroups[entry.groupId] ?? .empty)
    }

    /// The object an entry is about first: a post's own, the newest of
    /// what was folded in.
    public func object(of entry: TimelineEntry) -> ObjectView? {
        entry.objectIds.first.flatMap { objects(of: entry)[$0] }
    }

    /// Whether an entry happened in a subgroup, and not in this group.
    public func isElsewhere(_ entry: TimelineEntry) -> Bool {
        entry.groupId != groupId
    }

    /// The name of the subgroup an entry happened in.
    public func subgroupName(of entry: TimelineEntry) -> String? {
        guard isElsewhere(entry) else { return nil }
        return subgroups[entry.groupId]?.all(.groupProfile).first?.body.groupProfile?.name
    }

    /// The posts of this group among the entries shown, newest first.
    public var posts: [ObjectView] {
        entries.filter { $0.kind == .post && !isElsewhere($0) }.compactMap(object(of:))
    }

    /// A post entry's photos, oldest first, as the entry names them.
    public func photos(of entry: TimelineEntry) -> [ObjectView] {
        let held = objects(of: entry)
        return entry.photoIds.compactMap { held[$0] }
    }

    /// A post entry's comments, oldest first, as the entry names them.
    public func comments(of entry: TimelineEntry) -> [ObjectView] {
        let held = objects(of: entry)
        return entry.commentIds.compactMap { held[$0] }
    }

    /// The post's text.
    public static func text(of post: ObjectView) -> String {
        post.body.post?.text ?? ""
    }

    // MARK: An entry in words

    private func who(_ entry: TimelineEntry) -> String {
        guard let actor = entry.actor else { return "Someone" }
        if actor == userId { return "You" }
        return objects(of: entry).displayName(of: actor) ?? snapshot.displayName(of: actor) ?? String(actor.prefix(8))
    }

    /// What the entry's subject is called: its title as the core gives
    /// it, or what kind of thing it is where it has none.
    private func subject(_ entry: TimelineEntry) -> String {
        if !entry.subjectTitle.isEmpty { return entry.subjectTitle }
        switch entry.subjectType {
        case "Photo": return "a photo"
        case "Album": return "an album"
        case "Venue": return "a recommendation"
        case "Message": return "a message"
        case "Event": return "an event"
        case "Note": return "a note"
        case "TodoList": return "a list"
        case "TodoItem": return "a list item"
        case "ExpensePool": return "a pool"
        case "Expense": return "an expense"
        case "Poll": return "a poll"
        default: return "something that is no longer here"
        }
    }

    /// What the one object of an entry is called: the album made, the
    /// note started.
    private func made(_ entry: TimelineEntry) -> String {
        guard let object = object(of: entry) else { return "" }
        switch object.body {
        case let .album(body): return body.title
        case let .todoList(body): return body.title
        case let .note(body): return body.title
        case let .expensePool(body): return body.title
        case let .event(body): return body.title
        case let .poll(body): return body.question
        case let .venue(body): return body.name
        default: return ""
        }
    }

    /// One line for an entry: who did what, how many times, to what. The
    /// count is the core's.
    public func line(for entry: TimelineEntry) -> String {
        let (who, n, subject, made) = (who(entry), entry.count, subject(entry), made(entry))
        let one = n == 1
        switch entry.kind {
        case .post:
            return object(of: entry).map(TimelineModel.text(of:)) ?? ""
        case .photoAdded:
            return one ? "\(who) added a photo to \(subject)" : "\(who) added \(n) photos to \(subject)"
        case .albumCreated:
            return one ? "\(who) made the album \(made)" : "\(who) made \(n) albums"
        case .commented:
            return one ? "\(who) commented on \(subject)" : "\(who) left \(n) comments on \(subject)"
        case .reacted:
            return "\(who) reacted to \(subject)"
        case .listCreated:
            return one ? "\(who) made the list \(made)" : "\(who) made \(n) lists"
        case .todoAdded:
            return one ? "\(who) added an item to \(subject)" : "\(who) added \(n) items to \(subject)"
        case .todoTicked:
            return one ? "An item was ticked off in \(subject)" : "\(n) items were ticked off in \(subject)"
        case .noteCreated:
            return one ? "\(who) started the note \(made)" : "\(who) started \(n) notes"
        case .noteEdited:
            return "\(who) edited \(subject)"
        case .poolCreated:
            return one ? "\(who) made the pool \(made)" : "\(who) made \(n) pools"
        case .expenseAdded:
            if one, let expense = object(of: entry)?.body.expense {
                let what = expense.description.isEmpty ? subject : expense.description
                return "\(who) added \(MoneyText.format(expense.amount, expense.currency)) for \(what)"
            }
            return "\(who) added \(n) expenses to \(subject)"
        case .settled:
            return one ? "\(who) recorded a settlement in \(subject)" : "\(who) recorded \(n) settlements in \(subject)"
        case .eventCreated:
            return one ? "\(who) added the event \(made)" : "\(who) added \(n) events"
        case .pollStarted:
            return one ? "\(who) started a poll: \(made)" : "\(who) started \(n) polls"
        case .voted:
            return "\(who) voted in \(subject)"
        case .messageSent:
            return one ? "\(who) sent a message" : "\(who) sent \(n) messages"
        case .threadReply:
            return one ? "\(who) replied to \(subject)" : "\(who) replied \(n) times to \(subject)"
        case .venueAdded:
            return one ? "\(who) recommended \(made)" : "\(who) recommended \(n) places"
        }
    }

    /// Who wrote a subgroup's post, by the name they have there.
    public func line(byline entry: TimelineEntry) -> String {
        who(entry)
    }

    /// The symbol an entry is drawn with.
    public static func systemImage(for kind: TimelineKind) -> String {
        switch kind {
        case .post: "text.bubble"
        case .photoAdded, .albumCreated: "photo.on.rectangle"
        case .commented: "bubble.left"
        case .reacted: "face.smiling"
        case .listCreated, .todoAdded, .todoTicked: "checklist"
        case .noteCreated, .noteEdited: "note.text"
        case .poolCreated, .expenseAdded, .settled: "eurosign.circle"
        case .eventCreated: "calendar"
        case .pollStarted, .voted: "chart.bar"
        case .messageSent, .threadReply: "bubble.left.and.bubble.right"
        case .venueAdded: "map"
        }
    }

    /// Where an entry leads: what it is about. Something that happened in
    /// a subgroup leads to the subgroup.
    public func target(of entry: TimelineEntry) -> TimelineTarget {
        if isElsewhere(entry) { return .group(entry.groupId) }
        let single = entry.count == 1 ? entry.objectIds.first : nil
        switch entry.kind {
        case .post:
            return .none
        case .photoAdded:
            return entry.subjectId.map(TimelineTarget.album) ?? .section(.photos)
        case .albumCreated:
            return single.map(TimelineTarget.album) ?? .section(.photos)
        case .commented, .reacted:
            guard let subject = entry.subjectId else { return .none }
            switch entry.subjectType {
            case "Photo": return .photo(subject)
            case "Album": return .album(subject)
            case "Venue": return .venue(subject)
            case "Note": return .note(subject)
            case "ExpensePool": return .pool(subject)
            case "Message": return .section(.chat)
            case "Event": return .section(.calendar)
            case "Poll": return .section(.polls)
            case "TodoList", "TodoItem": return .section(.lists)
            case "Expense": return snapshot[subject]?.parentId.map(TimelineTarget.pool) ?? .section(.money)
            default: return .none
            }
        case .listCreated, .todoAdded, .todoTicked:
            return .section(.lists)
        case .noteCreated:
            return single.map(TimelineTarget.note) ?? .section(.notes)
        case .noteEdited:
            return entry.subjectId.map(TimelineTarget.note) ?? .section(.notes)
        case .poolCreated:
            return single.map(TimelineTarget.pool) ?? .section(.money)
        case .expenseAdded, .settled:
            return entry.subjectId.map(TimelineTarget.pool) ?? .section(.money)
        case .eventCreated:
            return .section(.calendar)
        case .pollStarted, .voted:
            return .section(.polls)
        case .messageSent, .threadReply:
            return .section(.chat)
        case .venueAdded:
            return single.map(TimelineTarget.venue) ?? .section(.places)
        }
    }

    // MARK: Writes

    /// A new post with its photos, then a sync. A photo that cannot be
    /// uploaded takes the whole post back.
    @discardableResult
    public func post(_ text: String, photos: [PreparedImage] = []) async throws -> Uuid {
        try await write {
            let id = try await core.createObject(groupId: groupId, parentId: nil, body: .post(Post(text: text)))
            do {
                for image in photos {
                    _ = try await attach(image, to: id)
                }
            } catch {
                try? await core.deleteObject(groupId: groupId, id: id)
                throw error
            }
            return id
        }
    }

    /// New text for an own post, then a sync.
    public func edit(_ id: Uuid, text: String) async throws {
        try await write { try await core.editObject(groupId: groupId, id: id, body: .post(Post(text: text))) }
    }
}
