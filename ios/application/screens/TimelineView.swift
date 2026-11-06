import DeappjeCore
import SwiftUI

/// A group's timeline as the core projects it: posts with their photos,
/// reactions and comments, and between them what else happened, one line
/// each, leading to what it is about; a composer; edit and delete on one's
/// own posts.
struct TimelineView: View {
    let screen: GroupScreenModel
    @State private var draft = ""
    @State private var attachments: [PreparedImage] = []
    @State private var editing: ObjectView?

    private var timeline: TimelineModel {
        screen.timeline
    }

    var body: some View {
        List {
            if timeline.entries.isEmpty {
                Text(timeline.shownKinds.isEmpty ? "Nothing here yet" : "No posts yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(timeline.entries, id: \.self) { entry in
                if entry.kind == .post {
                    PostRow(timeline: timeline, entry: entry, edit: { editing = $0 })
                } else {
                    ActivityRow(screen: screen, entry: entry)
                }
            }
            if timeline.hasMore {
                Button("Show earlier") {
                    Task { await timeline.loadMore() }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .refreshable { await timeline.settle() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: Binding(get: { timeline.shownKinds == [.post] }, set: { postsOnly in
                        Task { await timeline.show(postsOnly ? [.post] : []) }
                    })) {
                        Text("Everything").tag(false)
                        Text("Posts only").tag(true)
                    }
                } label: {
                    Label("Show", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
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

/// A post on the timeline: its text, its photos, who and when, then the
/// reactions as the core counted them and the comments. A subgroup's post
/// is shown as it is and leads to the subgroup.
private struct PostRow: View {
    let timeline: TimelineModel
    let entry: TimelineEntry
    let edit: (ObjectView) -> Void
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        if let post = timeline.object(of: entry) {
            VStack(alignment: .leading, spacing: 6) {
                if let subgroup = timeline.subgroupName(of: entry) {
                    if let app {
                        NavigationLink {
                            GroupDestination(model: app, groupId: entry.groupId)
                        } label: {
                            Label("In \(subgroup)", systemImage: "rectangle.stack")
                                .font(.caption.weight(.semibold))
                        }
                    } else {
                        Label("In \(subgroup)", systemImage: "rectangle.stack")
                            .font(.caption.weight(.semibold))
                    }
                }
                if !TimelineModel.text(of: post).isEmpty {
                    Text(TimelineModel.text(of: post))
                }
                PhotoStrip(model: timeline, photos: timeline.photos(of: entry), opens: !timeline.isElsewhere(entry))
                ObjectByline(object: post, author: timeline.isElsewhere(entry) ? timeline.line(byline: entry) : timeline.authorName(post))
                if timeline.isElsewhere(entry) {
                    ReadOnlyFeedback(timeline: timeline, entry: entry)
                } else {
                    FeedbackView(model: timeline, target: post.id, counts: entry.reactions, listed: timeline.comments(of: entry))
                }
            }
            .swipeActions {
                if !timeline.isElsewhere(entry), timeline.canChange(post) {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task { try? await timeline.delete(post.id) }
                    }
                    Button("Edit", systemImage: "pencil") { edit(post) }
                }
            }
        }
    }
}

/// What hangs under a subgroup's post, to read: writing there is the
/// subgroup's screen.
private struct ReadOnlyFeedback: View {
    let timeline: TimelineModel
    let entry: TimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !entry.reactions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.reactions, id: \.emoji) { reaction in
                        Text("\(reaction.emoji) \(reaction.count)")
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(reaction.mine ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
            }
            ForEach(timeline.comments(of: entry), id: \.id) { comment in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(timeline.name(of: comment.author))
                        .font(.caption.weight(.semibold))
                    Text(comment.body.comment?.text ?? "")
                        .font(.callout)
                }
            }
        }
    }
}

/// Something that happened, in one line, leading to what it is about.
private struct ActivityRow: View {
    let screen: GroupScreenModel
    let entry: TimelineEntry
    @Environment(AppModel.self) private var app: AppModel?

    private var timeline: TimelineModel {
        screen.timeline
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: TimelineModel.systemImage(for: entry.kind))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(timeline.line(for: entry))
                    .font(.callout)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    if let subgroup = timeline.subgroupName(of: entry) {
                        Text("In \(subgroup)")
                    }
                    Text(Date(timeIntervalSince1970: Double(entry.atMs) / 1000), style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        switch timeline.target(of: entry) {
        case .none:
            label
        case let .section(section):
            Button {
                Task { await screen.open(section) }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(section.title)")
        case let .album(id):
            NavigationLink {
                AlbumView(photos: screen.photos, albumId: id)
                    .task { await screen.photos.load() }
            } label: {
                label
            }
        case let .photo(id):
            NavigationLink {
                PhotoPage(model: screen.photos, photoId: id)
                    .task { await screen.photos.load() }
            } label: {
                label
            }
        case let .note(id):
            NavigationLink {
                NoteEditorView(notes: screen.notes, noteId: id)
                    .task { await screen.notes.load() }
            } label: {
                label
            }
        case let .pool(id):
            NavigationLink {
                PoolView(money: screen.money, poolId: id)
                    .task { await screen.money.load() }
            } label: {
                label
            }
        case let .venue(id):
            NavigationLink {
                VenueView(places: screen.places, venueId: id)
                    .task { await screen.places.load() }
            } label: {
                label
            }
        case let .group(id):
            if let app {
                NavigationLink {
                    GroupDestination(model: app, groupId: id)
                } label: {
                    label
                }
            } else {
                label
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
