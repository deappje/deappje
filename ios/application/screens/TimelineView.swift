import DeappjeCore
import SwiftUI

/// A group's posts, newest first, each with its photos, reactions and
/// comments, and a composer; own posts can be edited and deleted.
struct TimelineView: View {
    @Bindable var timeline: TimelineModel
    @State private var draft = ""
    @State private var attachments: [PreparedImage] = []
    @State private var editing: ObjectView?

    var body: some View {
        List {
            if timeline.posts.isEmpty {
                Text("No posts yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(timeline.posts, id: \.id) { post in
                VStack(alignment: .leading, spacing: 6) {
                    if !TimelineModel.text(of: post).isEmpty {
                        Text(TimelineModel.text(of: post))
                    }
                    PhotoStrip(model: timeline, photos: timeline.photos(of: post.id))
                    ObjectByline(object: post, author: timeline.authorName(post))
                    FeedbackView(model: timeline, target: post.id)
                }
                .swipeActions {
                    if timeline.canChange(post) {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task { try? await timeline.delete(post.id) }
                        }
                        Button("Edit", systemImage: "pencil") { editing = post }
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await timeline.settle() }
        .safeAreaInset(edge: .bottom) {
            if timeline.context.canWrite {
                ComposeBar(prompt: "Write a post", draft: $draft, attachments: $attachments) { files in
                    for file in files {
                        if let image = try? await timeline.prepare(file) {
                            attachments.append(image)
                        }
                    }
                } send: { text in
                    let photos = attachments
                    attachments = []
                    _ = try? await timeline.post(text, photos: photos)
                }
            }
        }
        .sheet(item: $editing) { post in
            EditTextSheet(title: "Edit post", prompt: "Post", text: TimelineModel.text(of: post)) { text in
                try? await timeline.edit(post.id, text: text)
            }
        }
    }
}

extension ObjectView: @retroactive Identifiable {}

/// Who wrote an object and when, whether it still waits in the outbox,
/// whether it was edited.
struct ObjectByline: View {
    let object: ObjectView
    let author: String
    /// Whether a later edit is said. Not for a photo: its file reference
    /// is written into it after the upload, which is no edit to a person.
    var marksEdits = true

    var body: some View {
        HStack(spacing: 6) {
            Text(author)
            Text(Date(timeIntervalSince1970: Double(object.authoredAtMs) / 1000), style: .relative)
            if object.pending {
                Image(systemName: "clock")
                    .accessibilityLabel("Not sent yet")
            }
            if marksEdits, object.editedAtMs > object.authoredAtMs {
                Text("edited")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// One growing text field and a send button, above the keyboard; where
/// the section takes pictures, the way to add them and the ones picked.
struct ComposeBar: View {
    let prompt: String
    @Binding var draft: String
    /// The pictures picked for what is being written; nil where the
    /// section takes none.
    var attachments: Binding<[PreparedImage]>?
    /// Turns picked files into attachments (the resize, the thumbnail).
    var attach: (([Data]) async -> Void)?
    let send: (String) async -> Void
    @State private var preparing = false

    private var trimmed: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nothingToSend: Bool {
        trimmed.isEmpty && (attachments?.wrappedValue.isEmpty ?? true)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let attachments {
                AttachmentStrip(attachments: attachments)
            }
            HStack(alignment: .bottom) {
                if let attach {
                    if preparing {
                        ProgressView()
                            .accessibilityLabel("Preparing pictures")
                    } else {
                        AttachPhotoMenu { files in
                            preparing = true
                            await attach(files)
                            preparing = false
                        }
                    }
                }
                TextField(prompt, text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                Button("Send", systemImage: "arrow.up.circle.fill") {
                    let text = trimmed
                    draft = ""
                    Task { await send(text) }
                }
                .labelStyle(.iconOnly)
                .font(.title2)
                .disabled(nothingToSend || preparing)
            }
            .padding()
        }
        .background(.bar)
    }
}

/// The whole text of something of one's own, to replace.
struct EditTextSheet: View {
    let title: String
    let prompt: String
    @State var text: String
    /// Whether nothing is something to save (a caption taken off).
    var allowEmpty = false
    let save: (String) async -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField(prompt, text: $text, axis: .vertical)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await save(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        }
                    }
                    .disabled(!allowEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
