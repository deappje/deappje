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

/// One note open in the editor. The body is the core's: `readNote` gives
/// the text its updates combine to, `saveNote` takes the whole text and
/// writes what changed as one update.
///
/// `saveNote` compares with the note as the core holds it at that moment,
/// not with what the editor started from, so a text that is older than the
/// core's would take out what another device wrote meanwhile. The editor
/// therefore saves before every sync, and after one it shows the core's
/// text whenever that moved.
@MainActor
@Observable
public final class NoteEditor {
    public let context: GroupContext
    public let noteId: Uuid
    /// The text on screen.
    public var text = ""
    /// The core's text when the editor last agreed with it.
    public private(set) var saved = ""
    /// What the last save was refused with.
    public var lastError: String?

    public init(context: GroupContext, noteId: Uuid) {
        self.context = context
        self.noteId = noteId
    }

    /// Whether the person typed something the core does not have yet.
    public var isDirty: Bool {
        text != saved
    }

    private func read() async -> String? {
        try? await context.core.readNote(groupId: context.groupId, noteId: noteId)
    }

    /// Reads the note's text out of the core.
    public func open() async {
        guard let current = await read() else { return }
        text = current
        saved = current
    }

    /// Hands the text to the core when it changed: one update in the
    /// outbox, pushed by the next sync. Returns whether one was written.
    @discardableResult
    public func commit() async throws -> Bool {
        guard isDirty else { return false }
        let writing = text
        do {
            let wrote = try await context.core.saveNote(groupId: context.groupId, noteId: noteId, text: writing)
            saved = writing
            lastError = nil
            return wrote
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

    /// After a sync: the core's text, when it is no longer the one the
    /// editor last agreed with.
    public func refresh() async {
        guard let current = await read(), current != saved else { return }
        text = current
        saved = current
    }
}
