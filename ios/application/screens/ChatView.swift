import DeappjeCore
import SwiftUI

/// A group's chat: messages oldest first, the newest at the bottom above
/// the composer; a reply quotes the start of what it answers; own messages
/// can be edited and deleted.
struct ChatView: View {
    @Bindable var chat: ChatModel
    @State private var draft = ""
    @State private var attachments: [PreparedImage] = []
    @State private var replyingTo: ObjectView?
    @State private var editing: ObjectView?
    @State private var deleting: ObjectView?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if chat.messages.isEmpty {
                        Text("No messages yet")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                    ForEach(chat.messages, id: \.id) { message in
                        MessageBubble(chat: chat, message: message, reply: { replyingTo = message }, edit: { editing = message }) {
                            // A thread's first message takes its replies
                            // with it: said before, not after.
                            if chat.replies(under: message).isEmpty {
                                Task { try? await chat.delete(message.id) }
                            } else {
                                deleting = message
                            }
                        }
                            .id(message.id)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .refreshable { await chat.settle() }
            .onChange(of: chat.messages.last?.id, initial: true) { _, last in
                if let last {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if chat.context.canWrite {
                VStack(spacing: 0) {
                    if let replyingTo {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Replying to \(chat.authorName(replyingTo))")
                                    .font(.caption.weight(.semibold))
                                Text(ChatModel.excerpt(ChatModel.text(of: replyingTo)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("Stop replying", systemImage: "xmark.circle.fill") { self.replyingTo = nil }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal)
                        .padding(.top, 8)
                        .background(.bar)
                    }
                    ComposeBar(prompt: "Message", draft: $draft, attachments: $attachments) { files in
                        for file in files {
                            if let image = try? await chat.prepare(file) {
                                attachments.append(image)
                            }
                        }
                    } send: { text in
                        let (photos, answered) = (attachments, replyingTo?.id)
                        attachments = []
                        replyingTo = nil
                        _ = try? await chat.send(text, replyTo: answered, photos: photos)
                    }
                }
            }
        }
        .sheet(item: $editing) { message in
            EditTextSheet(title: "Edit message", prompt: "Message", text: ChatModel.text(of: message)) { text in
                try? await chat.edit(message.id, text: text)
            }
        }
        .confirmationDialog("Delete this message and the replies to it?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete the message and its replies", role: .destructive) {
                if let message = deleting {
                    Task { try? await chat.delete(message.id) }
                }
                deleting = nil
            }
        }
    }
}

/// One message: one's own to the right, the others' to the left under
/// their name.
private struct MessageBubble: View {
    let chat: ChatModel
    let message: ObjectView
    let reply: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    private var mine: Bool {
        chat.isMine(message)
    }

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                if !mine {
                    Text(chat.authorName(message))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if chat.isReply(message) {
                    Text(chat.replyExcerpt(of: message) ?? "A message that is no longer here")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(.secondary)
                                .frame(width: 2)
                        }
                        .accessibilityLabel("In reply to: \(chat.replyExcerpt(of: message) ?? "a message that is no longer here")")
                }
                if !ChatModel.text(of: message).isEmpty {
                    Text(ChatModel.text(of: message))
                }
                PhotoStrip(model: chat, photos: chat.photos(of: message.id))
                HStack(spacing: 6) {
                    Text(Date(timeIntervalSince1970: Double(message.authoredAtMs) / 1000), style: .time)
                    if message.editedAtMs > message.authoredAtMs {
                        Text("edited")
                    }
                    if message.pending {
                        Image(systemName: "clock")
                            .accessibilityLabel("Not sent yet")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(mine ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .contextMenu {
                if chat.context.canWrite {
                    Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply)
                }
                if chat.canChange(message) {
                    Button("Edit", systemImage: "pencil", action: edit)
                    Button("Delete", systemImage: "trash", role: .destructive, action: delete)
                }
            }
            if !mine { Spacer(minLength: 40) }
        }
    }
}
