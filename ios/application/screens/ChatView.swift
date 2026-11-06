import DeappjeCore
import SwiftUI

/// A group's chat: messages oldest first, the newest at the bottom above
/// the composer; a reply quotes the start of what it answers; own messages
/// can be edited and deleted.
struct ChatView: View {
    @Bindable var chat: ChatModel
    /// Whether the group's side chats are listed above its own messages:
    /// in a group's chat, not in a side chat itself.
    var listsSideChats = true
    @Environment(AppModel.self) private var app: AppModel?
    @State private var newSideChat = false
    @State private var draft = ""
    @State private var attachments: [PreparedImage] = []
    @State private var replyingTo: ObjectView?
    @State private var editing: ObjectView?
    @State private var deleting: ObjectView?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if listsSideChats, let app {
                        SideChatBar(app: app, groupId: chat.groupId, canWrite: chat.context.canWrite) { newSideChat = true }
                    }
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
        .sheet(isPresented: $newSideChat) {
            if let app {
                NewSideChatSheet(app: app, chat: chat)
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

/// The group's side chats, above its own messages: each with what is
/// unread in it, and the way to start one.
private struct SideChatBar: View {
    let app: AppModel
    let groupId: Uuid
    let canWrite: Bool
    let new: () -> Void

    var body: some View {
        let chats = app.sideChats(of: groupId)
        if !chats.isEmpty || canWrite {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chats) { chat in
                        NavigationLink {
                            GroupDestination(model: app, groupId: chat.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .accessibilityHidden(true)
                                Text(chat.name)
                                if chat.unread > 0 {
                                    Text("\(chat.unread)")
                                        .font(.caption2.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor, in: Capsule())
                                }
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Side chat \(chat.name)")
                        .accessibilityValue(chat.unread > 0 ? "\(chat.unread) new" : "")
                    }
                    if canWrite {
                        Button("New side chat", systemImage: "plus.bubble", action: new)
                            .font(.subheadline)
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}

/// A new side chat: its name, and who of the group is in it.
private struct NewSideChatSheet: View {
    let app: AppModel
    let chat: ChatModel
    @State private var name = ""
    @State private var picked: Set<Uuid> = []
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                } footer: {
                    Text("A side chat is read by those you pick and nobody else in the group.")
                }
                Section("With") {
                    ForEach(chat.members.filter { $0.userId != chat.userId }, id: \.userId) { member in
                        Toggle(chat.name(of: member.userId), isOn: Binding(
                            get: { picked.contains(member.userId) },
                            set: { on in
                                if on { picked.insert(member.userId) } else { picked.remove(member.userId) }
                            }
                        ))
                    }
                }
                if let problem {
                    Section {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New side chat")
            .navigationBarTitleDisplayMode(.inline)
            .task { await chat.loadMembers() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        busy = true
                        Task {
                            if await app.createSideChat(name: name.trimmingCharacters(in: .whitespacesAndNewlines), in: chat.groupId, with: picked.sorted()) != nil {
                                dismiss()
                            } else {
                                problem = app.lastError
                                busy = false
                            }
                        }
                    }
                    .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// A side chat on its own screen: its messages, and under its menu who is
/// in it and its settings.
public struct SideChatScreen: View {
    let app: AppModel
    let groupId: Uuid
    @State private var chat: ChatModel
    @State private var destination: Destination?
    @Environment(\.dismiss) private var dismiss

    enum Destination: String, Identifiable, Hashable {
        case members, settings

        var id: String { rawValue }
    }

    public init(app: AppModel, groupId: Uuid) {
        self.app = app
        self.groupId = groupId
        _chat = State(initialValue: ChatModel(context: app.context(for: groupId)))
    }

    public var body: some View {
        VStack(spacing: 0) {
            ErrorBanner(message: chat.lastError)
            ChatView(chat: chat, listsSideChats: false)
        }
        .environment(app)
        .navigationTitle(app.groupNames[groupId] ?? "Side chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Members", systemImage: "person.2") { destination = .members }
                    Button("Settings", systemImage: "gearshape") { destination = .settings }
                } label: {
                    Label("Side chat", systemImage: "ellipsis.circle")
                }
            }
        }
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .members:
                MembersView(app: app, groupId: groupId) {
                    self.destination = nil
                    dismiss()
                }
            case .settings:
                GroupSettingsView(app: app, groupId: groupId) {
                    self.destination = nil
                    dismiss()
                }
            }
        }
        .task(id: app.revision) {
            let group = app.groups.first { $0.id == groupId }
            chat.context.role = group?.role ?? ""
            chat.context.parentGroupId = group?.parentGroupId
            await chat.load()
            // The side chat is on screen: all there is of it is seen.
            await app.core.markSeen(groupId: groupId, section: nil)
            await app.refreshUnread()
        }
        .safeAreaInset(edge: .bottom) {
            StatusFooter(model: app)
        }
    }
}
