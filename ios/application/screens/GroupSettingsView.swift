import DeappjeCore
import SwiftUI

/// A group's settings: its name, description, picture and how long its
/// messages are kept, which every member sees; and what this phone does
/// for the group, which stays here.
public struct GroupSettingsView: View {
    let app: AppModel
    let groupId: Uuid
    @State private var settings: GroupSettingsModel
    @State private var name = ""
    @State private var description = ""
    @State private var avatar: Data?
    @State private var kind = GroupKind.group
    @State private var retention: UInt32?
    @State private var loaded = false
    @State private var saved = false

    /// Called once the group was deleted: its screens are gone with it.
    let deleted: () -> Void
    @State private var deleting = false

    public init(app: AppModel, groupId: Uuid, deleted: @escaping () -> Void = {}) {
        self.app = app
        self.groupId = groupId
        self.deleted = deleted
        _settings = State(initialValue: GroupSettingsModel(context: app.context(for: groupId)))
    }

    private var isSubgroup: Bool {
        app.groups.first { $0.id == groupId }?.parentGroupId != nil
    }

    /// The choices, and what the group has now when another shell set
    /// something that is not among them.
    private var retentionChoices: [UInt32?] {
        var choices = GroupSettingsModel.retentionChoices
        if !choices.contains(retention) {
            choices.insert(retention, at: 1)
        }
        return choices
    }

    private var changed: Bool {
        guard let profile = settings.profile else { return !name.isEmpty }
        return profile.name != name || profile.description != description || profile.kind != kind || profile.messageRetentionMonths != retention
            || (profile.avatar.isEmpty ? nil : profile.avatar) != avatar
    }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    AvatarView(image: avatar, name: name, size: 56)
                    if settings.context.canWrite {
                        AttachPhotoMenu(limit: 1) { files in
                            if let file = files.first, let picture = try? Media.avatar(file) {
                                avatar = picture
                            }
                        }
                        if avatar != nil {
                            Button("Remove the picture", systemImage: "trash", role: .destructive) { avatar = nil }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                    }
                }
                TextField("Name", text: $name)
                TextField("Description", text: $description, axis: .vertical)
                if isSubgroup {
                    Picker("Shown as", selection: $kind) {
                        Text("A group").tag(GroupKind.group)
                        Text("A side chat").tag(GroupKind.chat)
                    }
                }
            } header: {
                Text("The group")
            }
            .disabled(!settings.context.canWrite)
            Section {
                Picker("Keep messages", selection: $retention) {
                    ForEach(retentionChoices, id: \.self) { months in
                        Text(GroupSettingsModel.title(ofRetention: months)).tag(months)
                    }
                }
            } footer: {
                if let problem = settings.lastError {
                    Text(problem)
                        .foregroundStyle(.red)
                } else {
                    Text("Chat messages older than this are deleted for everyone.")
                }
            }
            .disabled(!settings.context.canWrite)
            if settings.context.canWrite {
                Section {
                    Button(saved && !changed ? "Saved" : "Save") {
                        Task {
                            do {
                                try await settings.save(name: name.trimmingCharacters(in: .whitespacesAndNewlines), description: description.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, retentionMonths: retention, avatar: avatar)
                                saved = true
                            } catch {
                                saved = false
                            }
                        }
                    }
                    .disabled(!changed)
                }
            }
            if settings.context.isAdmin {
                Section {
                    Button("Delete this group", systemImage: "trash", role: .destructive) { deleting = true }
                } footer: {
                    Text("For everyone. The other members' phones keep what they hold until they forget the group; export it first if you want to keep it.")
                }
            }
            Section {
                ExportButton(title: "Export this group") { try await app.core.exportGroup(groupId: groupId) }
            } footer: {
                Text("Everything this phone holds of the group as one file, to read without the app. The full-size photos and files are not in it.")
            }
            Section {
                Picker("Upload quality", selection: Binding(get: { settings.uploadQuality }, set: { settings.uploadQuality = $0 })) {
                    Text("This phone's (\(app.preferences.uploadQuality.title))").tag(UploadQuality?.none)
                    ForEach(UploadQuality.allCases) { quality in
                        Text(quality.title).tag(UploadQuality?.some(quality))
                    }
                }
            } header: {
                Text("This phone")
            } footer: {
                Text("How large the photos you add to this group leave this phone. It sets what every member gets.")
            }
        }
        .confirmationDialog("Delete \(name.isEmpty ? "this group" : name) for everyone? Its posts, photos, chat, lists, notes, events, polls and money are removed from the server and from this phone, with its subgroups. This cannot be undone.", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete the group for everyone", role: .destructive) {
                Task {
                    if await app.deleteGroup(groupId) {
                        deleted()
                    } else {
                        settings.lastError = app.lastError
                    }
                }
            }
        }
        .navigationTitle("Group settings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.revision) {
            await settings.load()
            // What is on the form is the person's until they save; the
            // group's own is filled in once.
            guard !loaded, let profile = settings.profile else { return }
            name = profile.name
            description = profile.description
            avatar = profile.avatar.isEmpty ? nil : profile.avatar
            kind = profile.kind
            retention = profile.messageRetentionMonths
            loaded = true
        }
    }
}
