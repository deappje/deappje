import DeappjeCore
import SwiftUI

/// The groups the user is in, with the way into each, a new group, a join by
/// link and the approvals.
struct GroupsView: View {
    @Bindable var model: AppModel
    @State private var newGroup = false
    @State private var joining = false
    @State private var showingDevice = false

    var body: some View {
        List {
            if !model.notices.isEmpty {
                Section {
                    ForEach(model.notices) { notice in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(notice.text)
                                    .font(.callout)
                                if let words = notice.words {
                                    // The person's own words, to keep: they
                                    // can be selected, or copied whole.
                                    Text(words)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                        .accessibilityLabel("What you wrote: \(words)")
                                    Button("Copy what you wrote", systemImage: "doc.on.doc") {
                                        UIPasteboard.general.string = words
                                    }
                                    .font(.footnote)
                                    .buttonStyle(.borderless)
                                }
                            }
                            Spacer()
                            Button("Dismiss", systemImage: "xmark") { model.dismiss(notice) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            if model.groups.isEmpty, model.gone.isEmpty {
                ContentUnavailableView("No groups yet", systemImage: "person.3", description: Text("Make one, or join through a link someone sent you."))
            }
            ForEach(model.groupRows) { group in
                NavigationLink(value: group.id) {
                    VStack(alignment: .leading) {
                        Text(group.name ?? "Group")
                        if group.waiting {
                            Text("Waiting for a member to approve this device")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, group.isSubgroup ? 20 : 0)
                }
                // What changed since this device last looked: the core's count.
                .badge(Int(group.unread))
            }
            if !model.gone.isEmpty {
                Section {
                    ForEach(model.gone) { group in
                        GoneGroupRow(model: model, group: group)
                    }
                } header: {
                    Text("No longer yours")
                } footer: {
                    Text("This phone still holds what was in these groups. Forgetting one removes that for good.")
                }
            }
        }
        .navigationTitle("Groups")
        .navigationDestination(for: Uuid.self) { groupId in
            GroupDestination(model: model, groupId: groupId)
        }
        .navigationDestination(isPresented: $showingDevice) {
            ThisDeviceView(model: model)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    ApprovalsView(model: model)
                } label: {
                    Label("Approvals", systemImage: "checkmark.shield")
                }
                .badge(model.pending.count)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("New group", systemImage: "plus") { newGroup = true }
                    Button("Join by link", systemImage: "link") { joining = true }
                    Divider()
                    Button("This device", systemImage: "iphone") { showingDevice = true }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .refreshable {
            await model.sync()
            await model.refreshPending()
        }
        .safeAreaInset(edge: .bottom) {
            StatusFooter(model: model)
        }
        .sheet(isPresented: $newGroup) {
            TextSheet(title: "New group", prompt: "Name", action: "Create", prose: true) { name in
                _ = await model.createGroup(name: name)
            }
        }
        .sheet(isPresented: $joining) {
            TextSheet(title: "Join by link", prompt: "Paste the invite link", action: "Join") { link in
                _ = await model.join(link: link)
            }
        }
    }
}

/// One text field and one button, as a sheet.
struct TextSheet: View {
    let title: String
    let prompt: String
    let action: String
    /// Whether the text is prose (a name, a comment) and not a link: prose
    /// is capitalised and corrected as the keyboard does.
    var prose = false
    let perform: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                TextField(prompt, text: $text, axis: .vertical)
                    .textInputAutocapitalization(prose ? .sentences : .never)
                    .autocorrectionDisabled(!prose)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action) {
                        busy = true
                        Task {
                            await perform(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        }
                    }
                    .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// A group the server no longer has for this member: what happened to it,
/// and the way to forget what this phone still holds of it.
private struct GoneGroupRow: View {
    let model: AppModel
    let group: AppModel.GoneGroup
    @State private var forgetting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.name ?? "A group")
            Text(group.deleted ? "This group was deleted for everyone." : "You were removed from this group.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                ExportButton(title: "Export", make: { try await model.core.exportGroup(groupId: group.id) })
                Button("Forget", systemImage: "trash", role: .destructive) { forgetting = true }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .confirmationDialog("Forget \(group.name ?? "this group")? Everything this phone still holds of it is removed, and nothing can bring it back.", isPresented: $forgetting, titleVisibility: .visible) {
            Button("Forget it", role: .destructive) {
                Task { _ = await model.forget(group.id) }
            }
        }
    }
}
