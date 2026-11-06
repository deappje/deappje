import DeappjeCore
import Foundation

/// The type of an object, as a screen asks for it. The core hands every
/// object over as a typed `ObjectBody`; nothing here reads a value.
public enum ObjectKind: Hashable, Sendable {
    case groupProfile, memberProfile, inviteSecret, post, photo, album, comment, reaction, todoList, todoItem, note, noteUpdate
    case expense, settlement, ticketShare, expensePool, event, poll, vote, message, venue
}

extension ObjectKind {
    /// The type's name as the core's `listObjectsOf` takes it: the name
    /// of its `ObjectBody` variant.
    public var typeName: String {
        switch self {
        case .groupProfile: "GroupProfile"
        case .memberProfile: "MemberProfile"
        case .inviteSecret: "InviteSecret"
        case .post: "Post"
        case .photo: "Photo"
        case .album: "Album"
        case .comment: "Comment"
        case .reaction: "Reaction"
        case .todoList: "TodoList"
        case .todoItem: "TodoItem"
        case .note: "Note"
        case .noteUpdate: "NoteUpdate"
        case .expense: "Expense"
        case .settlement: "Settlement"
        case .ticketShare: "TicketShare"
        case .expensePool: "ExpensePool"
        case .event: "Event"
        case .poll: "Poll"
        case .vote: "Vote"
        case .message: "Message"
        case .venue: "Venue"
        }
    }
}

extension ObjectBody {
    /// Which type the body is.
    public var kind: ObjectKind {
        switch self {
        case .groupProfile: .groupProfile
        case .memberProfile: .memberProfile
        case .inviteSecret: .inviteSecret
        case .post: .post
        case .photo: .photo
        case .album: .album
        case .comment: .comment
        case .reaction: .reaction
        case .todoList: .todoList
        case .todoItem: .todoItem
        case .note: .note
        case .noteUpdate: .noteUpdate
        case .expense: .expense
        case .settlement: .settlement
        case .ticketShare: .ticketShare
        case .expensePool: .expensePool
        case .event: .event
        case .poll: .poll
        case .vote: .vote
        case .message: .message
        case .venue: .venue
        }
    }

    public var groupProfile: GroupProfile? { if case let .groupProfile(b) = self { b } else { nil } }
    public var memberProfile: MemberProfile? { if case let .memberProfile(b) = self { b } else { nil } }
    public var inviteSecret: InviteSecret? { if case let .inviteSecret(b) = self { b } else { nil } }
    public var post: Post? { if case let .post(b) = self { b } else { nil } }
    public var photo: Photo? { if case let .photo(b) = self { b } else { nil } }
    public var album: Album? { if case let .album(b) = self { b } else { nil } }
    public var comment: Comment? { if case let .comment(b) = self { b } else { nil } }
    public var reaction: Reaction? { if case let .reaction(b) = self { b } else { nil } }
    public var todoList: TodoList? { if case let .todoList(b) = self { b } else { nil } }
    public var todoItem: TodoItem? { if case let .todoItem(b) = self { b } else { nil } }
    public var note: Note? { if case let .note(b) = self { b } else { nil } }
    public var noteUpdate: NoteUpdate? { if case let .noteUpdate(b) = self { b } else { nil } }
    public var expense: Expense? { if case let .expense(b) = self { b } else { nil } }
    public var settlement: Settlement? { if case let .settlement(b) = self { b } else { nil } }
    public var ticketShare: TicketShare? { if case let .ticketShare(b) = self { b } else { nil } }
    public var expensePool: ExpensePool? { if case let .expensePool(b) = self { b } else { nil } }
    public var event: Event? { if case let .event(b) = self { b } else { nil } }
    public var poll: Poll? { if case let .poll(b) = self { b } else { nil } }
    public var vote: Vote? { if case let .vote(b) = self { b } else { nil } }
    public var message: Message? { if case let .message(b) = self { b } else { nil } }
    public var venue: Venue? { if case let .venue(b) = self { b } else { nil } }
}

extension ObjectBody {
    /// What a person calls a thing of this type, inside a sentence.
    public var noun: String {
        switch self {
        case .groupProfile: "group settings"
        case .memberProfile: "profile"
        case .inviteSecret: "invite"
        case .post: "post"
        case .photo: "photo"
        case .album: "album"
        case .comment: "comment"
        case .reaction: "reaction"
        case .todoList: "list"
        case .todoItem: "list item"
        case .note: "note"
        case .noteUpdate: "note text"
        case .expense: "expense"
        case .settlement: "settlement"
        case .ticketShare: "ticket"
        case .expensePool: "pool"
        case .event: "event"
        case .poll: "poll"
        case .vote: "vote"
        case .message: "message"
        case .venue: "recommendation"
        }
    }

    /// The words a person typed into it, where it holds some: a post's
    /// text, a list's title, a recommendation's name and notes. Nil where
    /// it holds none the shell can read (a vote, a settlement, a note's
    /// update, which only the core opens).
    public var words: String? {
        let lines: [String]
        switch self {
        case let .post(body): lines = [body.text]
        case let .comment(body): lines = [body.text]
        case let .message(body): lines = [body.text]
        case let .todoList(body): lines = [body.title]
        case let .todoItem(body): lines = [body.text]
        case let .note(body): lines = [body.title]
        case let .expense(body): lines = [body.description]
        case let .expensePool(body): lines = [body.title]
        case let .event(body): lines = [body.title, body.location]
        case let .poll(body): lines = [body.question] + body.options.map(\.text)
        case let .venue(body): lines = [body.name, body.address, body.notes]
        case let .album(body): lines = [body.title]
        case let .photo(body): lines = [body.caption]
        case let .reaction(body): lines = [body.emoji]
        case let .memberProfile(body): lines = [body.displayName]
        case let .groupProfile(body): lines = [body.name, body.description]
        case .noteUpdate, .settlement, .vote, .ticketShare, .inviteSecret: lines = []
        }
        let kept = lines.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }
}

extension ObjectView {
    /// Which type the object is.
    public var kind: ObjectKind { body.kind }
}

extension Array where Element == ObjectView {
    /// The objects of one type, in the order the core listed them.
    public func of(_ kind: ObjectKind) -> [ObjectView] {
        filter { $0.kind == kind }
    }
}
