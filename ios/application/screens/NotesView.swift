import DeappjeCore
import SwiftUI

/// A group's notes by title; a note opens in the editor.
struct NotesView: View {
    @Bindable var notes: NotesModel
    @State private var creating = false

    var body: some View {
        List {
            if notes.notes.isEmpty {
                Text("No notes yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(notes.notes, id: \.id) { note in
                NavigationLink {
                    NoteEditorView(notes: notes, noteId: note.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NotesModel.title(of: note).isEmpty ? "Untitled" : NotesModel.title(of: note))
                        ObjectByline(object: note, author: notes.authorName(note))
                    }
                }
            }
            .onDelete { offsets in
                guard notes.context.canWrite else { return }
                let gone = offsets.map { notes.notes[$0].id }
                Task {
                    for id in gone {
                        try? await notes.delete(id)
                    }
                }
            }
            .deleteDisabled(!notes.context.canWrite)
        }
        .listStyle(.plain)
        .refreshable { await notes.settle() }
        .toolbar {
            if notes.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New note", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            TextSheet(title: "New note", prompt: "Title", action: "Create", prose: true) { title in
                _ = try? await notes.createNote(title: title)
            }
        }
    }
}

/// One note in the editor. What is typed is saved a moment after the
/// typing stops, before every sync, and on leaving; after a sync the text
/// is the core's, with whatever another device wrote merged in.
public struct NoteEditorView: View {
    let notes: NotesModel
    let noteId: Uuid
    @State private var editor: NoteEditor
    @State private var renaming = false
    @State private var pendingSave: Task<Void, Never>?
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.dismiss) private var dismiss

    public init(notes: NotesModel, noteId: Uuid) {
        self.notes = notes
        self.noteId = noteId
        _editor = State(initialValue: notes.editor(for: noteId))
    }

    private var title: String {
        notes.snapshot[noteId].map(NotesModel.title(of:)) ?? ""
    }

    public var body: some View {
        @Bindable var editor = editor
        VStack(spacing: 0) {
            ErrorBanner(message: editor.lastError)
            TextEditor(text: $editor.text)
                .padding(.horizontal, 12)
                .disabled(!notes.context.canWrite)
                .accessibilityLabel("Note")
        }
        .navigationTitle(title.isEmpty ? "Untitled" : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if notes.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Rename", systemImage: "pencil") { renaming = true }
                        Button("Delete note", systemImage: "trash", role: .destructive) {
                            Task {
                                pendingSave?.cancel()
                                try? await notes.delete(noteId)
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Note", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .task {
            await editor.open()
            app?.beforeSync = { [editor] in _ = try? await editor.commit() }
        }
        .onChange(of: app?.revision) {
            Task { await editor.refresh() }
        }
        .onChange(of: editor.text) {
            pendingSave?.cancel()
            guard editor.isDirty else { return }
            pendingSave = Task {
                guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
                try? await editor.save()
            }
        }
        .onDisappear {
            pendingSave?.cancel()
            app?.beforeSync = nil
            Task {
                try? await editor.save()
                await notes.load()
            }
        }
        .sheet(isPresented: $renaming) {
            EditTextSheet(title: "Rename note", prompt: "Title", text: title) { title in
                try? await notes.rename(noteId, title: title)
            }
        }
    }
}
