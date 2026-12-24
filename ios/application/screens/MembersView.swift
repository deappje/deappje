import DeappjeCore
import SwiftUI

/// A member's picture in a group, or their initial where they set none.
struct AvatarView: View {
    let image: Data?
    let name: String
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let image, let picture = UIImage(data: image) {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
            } else {
                Circle()
                    .fill(.quaternary)
                    .overlay {
                        Text(name.prefix(1).uppercased())
                            .font(.system(size: size * 0.45, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A group's members with their roles. An admin changes a role and
/// removes a member, after which the keys are rotated; everyone edits
/// their own profile, and leaves.
public struct MembersView: View {
    let app: AppModel
    let groupId: Uuid
    /// Called once the member has left: the group is gone from the list.
    let left: () -> Void
    @State private var members: MembersModel
    @State private var editingProfile = false
    @State private var removing: MembersModel.Row?
    @State private var removingDevice: DeviceView?
    @State private var leaving = false

    public init(app: AppModel, groupId: Uuid, left: @escaping () -> Void = {}) {
        self.app = app
        self.groupId = groupId
        self.left = left
        _members = State(initialValue: MembersModel(context: app.context(for: groupId)))
    }

    private func name(_ row: MembersModel.Row) -> String {
        row.displayName ?? String(row.userId.prefix(8))
    }

    public var body: some View {
        List {
            Section {
                ForEach(members.rows) { row in
                    HStack(spacing: 12) {
                        AvatarView(image: row.avatar, name: name(row))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.isMe ? "\(name(row)) (you)" : name(row))
                            Text(MembersModel.title(of: row.role))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if members.canManage(row) {
                            Menu {
                                Picker("Role", selection: Binding(get: { row.role }, set: { role in
                                    Task { try? await members.setRole(of: row.userId, to: role) }
                                })) {
                                    ForEach(MembersModel.roles, id: \.self) { role in
                                        Text(MembersModel.title(of: role)).tag(role)
                                    }
                                }
                                Button("Remove from the group", systemImage: "person.badge.minus", role: .destructive) { removing = row }
                            } label: {
                                Label("Manage \(name(row))", systemImage: "ellipsis.circle")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let note = members.staleNote {
                        Text(note)
                    }
                    if members.context.isAdmin {
                        Text("Removing a member makes a new key for the group: what is written from then on, their devices cannot read.")
                    }
                }
            }
            Section {
                if members.sharedPositions.isEmpty {
                    Text("Nobody else shares their location here now.")
                        .foregroundStyle(.secondary)
                }
                // Who, how long ago and until when: never the place itself
                // until the map draws it on the project's own tiles.
                ForEach(members.sharedPositions) { position in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(position.name, systemImage: "location.fill")
                        Text(members.said(position))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("shared-position")
                }
            } header: {
                Text("Sharing their location")
            } footer: {
                Text("A phone that stands still sends nothing new, so an older position can mean it has not moved.")
            }
            if members.canAdd {
                Section {
                    if members.candidates.isEmpty {
                        Text("Everyone in the group above is in this one.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(members.candidates, id: \.userId) { candidate in
                        HStack {
                            Text(candidate.name ?? String(candidate.userId.prefix(8)))
                            Spacer()
                            Button("Add") {
                                Task { try? await members.add(candidate.userId) }
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Add \(candidate.name ?? "this member")")
                        }
                    }
                } header: {
                    Text("Add from the group above")
                } footer: {
                    Text("Someone you add reads this subgroup from their phone's next sync on. Nobody has to approve it: they are in the group above.")
                }
            }
            if !members.devices.isEmpty {
            Section {
                ForEach(members.devices, id: \.deviceId) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(members.name(of: device.userId)), \(device.platform)\(device.thisDevice ? " (this device)" : "")")
                            Text(device.fingerprint)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if members.canRemove(device) {
                            Button("Remove", role: .destructive) { removingDevice = device }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove your \(device.platform) device \(device.fingerprint)")
                        }
                    }
                }
            } header: {
                Text("Devices that can read this group")
            } footer: {
                Text("You can remove a device of your own, a phone you lost for one. Every group it could read then gets a new key.")
            }
            }
            Section("You") {
                if members.canEditProfile(of: members.userId) {
                    Button("Your profile in this group", systemImage: "person.crop.circle") { editingProfile = true }
                }
                Button("Leave this group", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { leaving = true }
            }
            ErrorBanner(message: members.lastError)
        }
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await members.settle() }
        .task(id: app.revision) { await members.load() }
        .sheet(isPresented: $editingProfile) {
            ProfileForm(members: members)
        }
        .confirmationDialog("Remove \(removing.map(name) ?? "this member") from the group?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let row = removing {
                    Task { try? await members.remove(row.userId) }
                }
                removing = nil
            }
        }
        .confirmationDialog("Remove this device? It can no longer read any of your groups, and what it still holds stays on it until it is wiped.", isPresented: Binding(get: { removingDevice != nil }, set: { if !$0 { removingDevice = nil } }), titleVisibility: .visible) {
            Button("Remove the device", role: .destructive) {
                if let device = removingDevice {
                    Task { try? await members.removeDevice(device.deviceId) }
                }
                removingDevice = nil
            }
        }
        .confirmationDialog("Leave this group? This phone forgets what it holds of it.", isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave", role: .destructive) {
                Task {
                    if await app.leaveGroup(groupId) {
                        left()
                    } else {
                        members.lastError = app.lastError
                    }
                }
            }
        }
    }
}

/// The signed-in member's profile in one group: a name, a birthday if
/// they give one, a picture.
private struct ProfileForm: View {
    let members: MembersModel
    @State private var name: String
    @State private var avatar: Data?
    @State private var hasBirthday: Bool
    @State private var month: Int
    @State private var day: Int
    @State private var knowsYear: Bool
    @State private var year: Int
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(members: MembersModel) {
        self.members = members
        let profile = members.profile(of: members.userId)
        _name = State(initialValue: profile?.displayName ?? "")
        _avatar = State(initialValue: profile.flatMap { $0.avatar.isEmpty ? nil : $0.avatar })
        _hasBirthday = State(initialValue: profile?.birthday != nil)
        _month = State(initialValue: Int(profile?.birthday?.month ?? 1))
        _day = State(initialValue: Int(profile?.birthday?.day ?? 1))
        _knowsYear = State(initialValue: profile?.birthday?.year != nil)
        _year = State(initialValue: Int(profile?.birthday?.year ?? 1990))
    }

    private var birthday: Birthday? {
        hasBirthday ? Birthday(month: UInt32(month), day: UInt32(day), year: knowsYear ? UInt32(year) : nil) : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        AvatarView(image: avatar, name: name, size: 56)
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
                    TextField("Your name in this group", text: $name)
                }
                Section {
                    Toggle("Birthday", isOn: $hasBirthday)
                    if hasBirthday {
                        Picker("Month", selection: $month) {
                            ForEach(1...12, id: \.self) { month in
                                Text(Calendar.current.monthSymbols[month - 1]).tag(month)
                            }
                        }
                        Picker("Day", selection: $day) {
                            ForEach(1...31, id: \.self) { day in
                                Text("\(day)").tag(day)
                            }
                        }
                        Toggle("With the year", isOn: $knowsYear)
                        if knowsYear {
                            Picker("Year", selection: $year) {
                                ForEach((1900...Calendar.current.component(.year, from: Date())).reversed(), id: \.self) { year in
                                    Text(String(year)).tag(year)
                                }
                            }
                        }
                    }
                } footer: {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(.red)
                    } else {
                        Text("The members of this group see this, and nobody else.")
                    }
                }
            }
            .navigationTitle("Your profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            do {
                                try await members.saveProfile(displayName: name.trimmingCharacters(in: .whitespacesAndNewlines), birthday: birthday, avatar: avatar)
                                dismiss()
                            } catch {
                                problem = members.lastError
                            }
                        }
                    }
                }
            }
        }
    }
}
