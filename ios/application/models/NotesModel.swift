import DeappjeCore
import Foundation
import Observation

/// One group's notes.
@MainActor
@Observable
public final class NotesModel: SectionModel {
    /// Notes; a note's body is read through the core, not from its updates.
    public override var kinds: [ObjectKind] {
        [.note]
    }

    /// The notes, by title.
    public var notes: [ObjectView] {
        snapshot.all(.note).sorted { a, b in
            let order = NotesModel.title(of: a).localizedCaseInsensitiveCompare(NotesModel.title(of: b))
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    /// The note's title.
    public static func title(of note: ObjectView) -> String {
        note.body.note?.title ?? ""
    }

    /// A new note, empty.
    @discardableResult
    public func createNote(title: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .note(Note(title: title))) }
    }

    /// A new title for a note.
    public func rename(_ note: Uuid, title: String) async throws {
        try await write { try await core.editObject(groupId: groupId, id: note, body: .note(Note(title: title))) }
    }

    /// The editor of one note.
    public func editor(for note: Uuid) -> NoteEditor {
        NoteEditor(context: context, noteId: note)
    }
}

/// One note open in the editor. The body is the core's, and the editor
/// holds a session on it (`openNote`): the text, and what that text stands
/// on. A save hands the editor's text to that session
/// (`saveNoteSession`), which writes what the person changed since the
/// session began as one update, never against what a sync brought since,
/// and answers the note as it is now, with everyone's changes merged in,
/// as the session to go on from. So a line another device wrote while this
/// one was typing is kept, whenever the sync that brought it ran: nothing
/// is saved "before a sync", and nothing is ever replaced.
///
/// The rule the core sets for the answer (`core/AGENTS.md`): when the
/// editor still holds the text it sent, it shows the answered text and
/// goes on from the answered session, closing its own; when the person
/// typed on while the call ran, it keeps its own session, which now stands
/// on what it just saved, and closes the answered one.
@MainActor
@Observable
public final class NoteEditor {
    public let context: GroupContext
    public let noteId: Uuid
    /// The text on screen.
    public var text = ""
    /// The text the editor's session stands on: the person's words as the
    /// core last took them.
    public private(set) var saved = ""
    /// What the last save was refused with.
    public var lastError: String?
    /// The core's session; nil until the note is opened and once closed.
    private var session: Uuid?
    /// The editor's calls to the core, one after another: a save typed
    /// into and a refresh after a sync never cross on one session.
    private var queue: Task<Void, Never>?

    public init(context: GroupContext, noteId: Uuid) {
        self.context = context
        self.noteId = noteId
    }

    private var core: Core { context.core }

    /// Whether the person typed something the core does not have yet.
    public var isDirty: Bool {
        text != saved
    }

    /// Whether the note is open: there is a session to save through.
    public var isOpen: Bool {
        session != nil
    }

    /// Runs after whatever the editor asked of the core before it.
    private func inTurn<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let before = queue
        let mine = Task { @MainActor in
            await before?.value
            return try await work()
        }
        queue = Task { @MainActor in _ = try? await mine.value }
        return try await mine.value
    }

    /// Opens the note: its text as the device holds it, and a session on it.
    public func open() async {
        _ = try? await inTurn { [self] in
            guard session == nil else { return }
            try await begin()
        }
    }

    /// A fresh session, and its text on screen.
    private func begin() async throws {
        let opened = try await core.openNote(groupId: context.groupId, noteId: noteId)
        session = opened.sessionId
        text = opened.text
        saved = opened.text
    }

    /// Hands the text to the core when the person changed it: one update
    /// in the outbox, pushed by the next sync, and on screen the note with
    /// what other devices wrote merged in. Returns whether an update was
    /// written.
    @discardableResult
    public func commit() async throws -> Bool {
        guard isDirty else { return false }
        return try await inTurn { [self] in try await exchange() }
    }

    /// One save through the session, by the core's rule for its answer.
    private func exchange() async throws -> Bool {
        guard let session else { return false }
        let sent = text
        do {
            let answered: NoteSession
            do {
                answered = try await core.saveNoteSession(sessionId: session, text: sent)
            } catch CoreError.Invalid {
                // The core no longer holds the session (it keeps the newest
                // few): the note is opened again, as the core says to, and
                // what was typed goes in against the note as it is now.
                let again = try await core.openNote(groupId: context.groupId, noteId: noteId)
                self.session = again.sessionId
                answered = try await core.saveNoteSession(sessionId: again.sessionId, text: sent)
            }
            let own = self.session ?? session
            if text == sent {
                // Still what was sent: the merged note is shown and the
                // editor goes on from the answered session.
                text = answered.text
                saved = answered.text
                self.session = answered.sessionId
                if own != answered.sessionId {
                    await core.closeNoteSession(sessionId: own)
                }
            } else {
                // The person typed on while the call ran: their session
                // stands on what it just saved, and the next save sends
                // only what came after.
                saved = sent
                if own != answered.sessionId {
                    await core.closeNoteSession(sessionId: answered.sessionId)
                }
            }
            lastError = nil
            return answered.saved
        } catch {
            lastError = ErrorText.describe(error)
            throw error
        }
    }

    /// Saves, syncs, and shows what the note is now: the person's words
    /// and whatever another device wrote meanwhile, merged by the core.
    /// Nothing typed, nothing synced.
    public func save() async throws {
        guard try await commit() else { return }
        await context.sync()
        await refresh()
    }

    /// After a sync: the note as it is now, under what the person has
    /// typed. One who may write saves through the session, which merges
    /// (and writes nothing when nothing was typed); a viewer, who saves
    /// nothing, opens the note again.
    public func refresh() async {
        _ = try? await inTurn { [self] in
            guard let session else { return }
            if context.canWrite {
                _ = try await exchange()
            } else {
                try await begin()
                await core.closeNoteSession(sessionId: session)
            }
        }
    }

    /// Ends the session, when the editor goes away. What was typed and
    /// not saved is saved first by the screen (`save`).
    public func close() async {
        _ = try? await inTurn { [self] in
            guard let session else { return }
            self.session = nil
            await core.closeNoteSession(sessionId: session)
        }
    }
}
