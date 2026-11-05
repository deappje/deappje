import DeappjeCore
import SwiftUI

/// The reactions a person picks from. A reaction is any text the core
/// takes; these are the ones the screen offers.
enum ReactionChoices {
    static let all = ["👍", "❤️", "😂", "😮", "😢", "🎉"]
}

/// What hangs under a post, a photo or a venue: the reactions, then the
/// comments oldest first, and the ways to add one's own. Under a post the
/// reactions are the core's counts per emoji (the timeline entry's);
/// elsewhere each member's reaction is shown as it is.
struct FeedbackView: View {
    let model: SectionModel
    let target: Uuid
    /// The reactions counted per emoji, where the core counted them.
    var counts: [ReactionCount]?
    /// The comments to show, where the core named them; the target's own
    /// otherwise.
    var listed: [ObjectView]?
    @State private var commenting = false
    @State private var editing: ObjectView?

    private var mine: ObjectView? {
        model.myReaction(on: target)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            reactions
            ForEach(listed ?? model.comments(of: target), id: \.id) { comment in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.authorName(comment))
                        .font(.caption.weight(.semibold))
                    Text(comment.body.comment?.text ?? "")
                        .font(.callout)
                    if comment.pending {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Not sent yet")
                    }
                }
                .accessibilityElement(children: .combine)
                .contextMenu {
                    if model.canChange(comment) {
                        Button("Edit", systemImage: "pencil") { editing = comment }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task { try? await model.delete(comment.id) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $commenting) {
            TextSheet(title: "Comment", prompt: "Write a comment", action: "Send", prose: true) { text in
                _ = try? await model.comment(on: target, text: text)
            }
        }
        .sheet(item: $editing) { comment in
            EditTextSheet(title: "Edit comment", prompt: "Comment", text: comment.body.comment?.text ?? "") { text in
                try? await model.editComment(comment.id, text: text)
            }
        }
    }

    private var reactions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let counts {
                    ForEach(counts, id: \.emoji) { reaction in
                        Text("\(reaction.emoji) \(reaction.count)")
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(reaction.mine ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                            .accessibilityLabel("\(reaction.count) reacted \(reaction.emoji)\(reaction.mine ? ", you among them" : "")")
                    }
                } else {
                    ForEach(model.reactions(of: target), id: \.id) { reaction in
                        Text("\(reaction.body.reaction?.emoji ?? "") \(model.authorName(reaction))")
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(reaction.author == model.userId ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                            .accessibilityLabel("\(model.authorName(reaction)) reacted \(reaction.body.reaction?.emoji ?? "")")
                    }
                }
                if model.context.canWrite {
                    Menu {
                        ForEach(ReactionChoices.all, id: \.self) { emoji in
                            Button(emoji) {
                                Task { _ = try? await model.react(to: target, emoji: emoji) }
                            }
                        }
                        if mine != nil {
                            Divider()
                            Button("Remove my reaction", systemImage: "xmark", role: .destructive) {
                                Task { try? await model.removeReaction(from: target) }
                            }
                        }
                    } label: {
                        Label(mine == nil ? "React" : "Change my reaction", systemImage: "face.smiling")
                            .labelStyle(.iconOnly)
                            .padding(4)
                    }
                    Button("Comment", systemImage: "bubble.left") { commenting = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .padding(4)
                }
            }
        }
    }
}

/// A photo's thumbnail, as it travels inside the photo's value.
struct ThumbnailView: View {
    let photo: ObjectView

    var body: some View {
        Group {
            if let data = photo.body.photo?.thumbnail, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        .accessibilityLabel(label)
    }

    private var label: String {
        let caption = photo.body.photo?.caption ?? ""
        return caption.isEmpty ? "Photo" : "Photo: \(caption)"
    }
}

/// The photos under a post or a message, side by side; a tap opens one
/// full size.
struct PhotoStrip: View {
    let model: SectionModel
    let photos: [ObjectView]
    /// Whether a tap opens the photo: not for a subgroup's, which this
    /// group's model does not hold.
    var opens = true
    @State private var showing: ObjectView?

    var body: some View {
        if !photos.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(photos, id: \.id) { photo in
                        Button {
                            showing = photo
                        } label: {
                            ThumbnailView(photo: photo)
                                .frame(width: 120, height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(!opens)
                        .accessibilityHint(opens ? "Opens the photo" : "")
                    }
                }
            }
            .sheet(item: $showing) { photo in
                NavigationStack {
                    PhotoPage(model: model, photoId: photo.id)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showing = nil }
                            }
                        }
                }
            }
        }
    }
}
