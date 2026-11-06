import DeappjeCore
import Foundation
import Observation

/// One group's chat: its messages, oldest first, each reply with what it
/// answers, and the writes a person makes. Old messages going after the
/// group's retention is the core's sweep and waits for it.
@MainActor
@Observable
public final class ChatModel: SectionModel {
    /// Messages and their pictures.
    public override var kinds: [ObjectKind] {
        [.message, .photo]
    }

    /// How much of a message a reply quotes.
    public static let excerptLength = 80

    /// The messages this device can read, oldest first.
    public var messages: [ObjectView] {
        snapshot.all(.message).sorted(by: GroupSnapshot.oldestFirst)
    }

    /// The message's text.
    public static func text(of message: ObjectView) -> String {
        message.body.message?.text ?? ""
    }

    /// Whether the message answers another one.
    public func isReply(_ message: ObjectView) -> Bool {
        message.body.message?.replyTo != nil
    }

    /// The message a reply answers, while this device holds it.
    public func repliedTo(_ message: ObjectView) -> ObjectView? {
        message.body.message?.replyTo.flatMap { snapshot[$0] }
    }

    /// The start of the message a reply answers, shown above the reply;
    /// nil when that message is gone or this is no reply.
    public func replyExcerpt(of message: ObjectView) -> String? {
        guard let parent = repliedTo(message) else { return nil }
        return ChatModel.excerpt(ChatModel.text(of: parent))
    }

    /// The replies that hang under a thread's first message: deleting it
    /// deletes them, and the screen says so first.
    public func replies(under message: ObjectView) -> [ObjectView] {
        snapshot.children(of: message.id, .message)
    }

    /// The first line of a text, cut at `excerptLength` characters.
    public static func excerpt(_ text: String) -> String {
        let line = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        return line.count > excerptLength ? String(line.prefix(excerptLength)) + "…" : line
    }

    /// A message, with its pictures, then a sync. A reply names the
    /// message it answers and hangs under that message's thread, so it
    /// goes when the thread's first message does.
    @discardableResult
    public func send(_ text: String, replyTo: Uuid? = nil, photos: [PreparedImage] = []) async throws -> Uuid {
        let thread = replyTo.flatMap { snapshot[$0] }.map { $0.parentId ?? $0.id }
        return try await write {
            let id = try await core.createObject(groupId: groupId, parentId: thread, body: .message(Message(text: text, replyTo: thread == nil ? nil : replyTo)))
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

    /// New text for an own message; what it answers stays.
    public func edit(_ id: Uuid, text: String) async throws {
        let replyTo = snapshot[id]?.body.message?.replyTo
        try await write { try await core.editObject(groupId: groupId, id: id, body: .message(Message(text: text, replyTo: replyTo))) }
    }
}
