import DeappjeCore
import SwiftUI

/// One group: its title, under it the scrolling bar of sections in their
/// fixed order (docs/01-deappje/07-shells.md, "Screen map"), and the open
/// section. A device without the group's keys sees its code instead.
public struct GroupScreen: View {
    @Bindable var model: AppModel
    let groupId: Uuid
    @State private var screen: GroupScreenModel
    @State private var destination: Destination?
    @State private var newSubgroup = false
    @State private var sharingLocation = false
    @Environment(\.dismiss) private var dismiss

    /// The screens about the group itself, reached from its menu.
    enum Destination: String, Identifiable, Hashable {
        case members, invite, settings

        var id: String { rawValue }
    }

    /// `section` is the one to open on; the timeline unless said.
    public init(model: AppModel, groupId: Uuid, section: GroupSection = .timeline) {
        self.model = model
        self.groupId = groupId
        _screen = State(initialValue: GroupScreenModel(context: model.context(for: groupId), section: section))
    }

    private var group: GroupView? {
        model.groups.first { $0.id == groupId }
    }

    private var holdsKeys: Bool {
        group?.holdsKeys ?? false
    }

    private var groupName: String {
        model.groupNames[groupId] ?? "this group"
    }

    /// A member shares their position; a viewer writes nothing, so is
    /// not offered it.
    private var mayShareLocation: Bool {
        holdsKeys && group?.role != "viewer"
    }

    private var sharing: Bool {
        model.positions.isSharing(in: groupId)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if holdsKeys {
                SectionBar(sections: screen.sections, selected: screen.section, unread: screen.unreadCount(in:)) { section in
                    Task { await screen.open(section) }
                }
                Divider()
                ErrorBanner(message: screen.model(for: screen.section).lastError)
                    .padding(.top, 6)
                section
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if group == nil {
                // The server no longer lists it for this member: deleted,
                // or removed from. What the phone holds is on the groups list.
                ContentUnavailableView("No longer yours", systemImage: "person.crop.circle.badge.xmark", description: Text("This group was deleted, or you were removed from it. What this phone still holds of it is on the groups list, to export or to forget."))
            } else {
                ContentUnavailableView {
                    Label("Waiting for approval", systemImage: "key")
                } description: {
                    Text("A member of this group approves this device by comparing its code:\n\(model.fingerprint)")
                        .font(.body.monospaced())
                }
            }
        }
        .environment(model)
        .navigationTitle(model.groupNames[groupId] ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Members", systemImage: "person.2") { destination = .members }
                    if holdsKeys {
                        if group?.role == "admin" {
                            Button("Invite", systemImage: "person.badge.plus") { destination = .invite }
                        }
                        Button("Group settings", systemImage: "gearshape") { destination = .settings }
                        if mayShareLocation {
                            Button(sharing ? "Share my location until another time" : "Share my location", systemImage: "location") { sharingLocation = true }
                            if sharing {
                                Button("Stop sharing my location", systemImage: "location.slash") {
                                    Task { await model.positions.stop(in: groupId) }
                                }
                            }
                        }
                        if (screen.unread?.total ?? 0) > 0 {
                            Button("Mark everything as seen", systemImage: "checkmark.circle") {
                                Task { await screen.markAllSeen() }
                            }
                        }
                        if group?.role == "admin", group?.parentGroupId == nil {
                            Button("New subgroup", systemImage: "rectangle.stack.badge.plus") { newSubgroup = true }
                        }
                    }
                } label: {
                    Label("Group", systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Share your location with \(groupName)?", isPresented: $sharingLocation, titleVisibility: .visible) {
            ForEach(PositionSharing.Length.allCases) { length in
                Button(length.title) {
                    Task { await model.positions.share(in: groupId, for: length) }
                }
            }
        } message: {
            Text("The members of \(groupName) see where this phone is, and how long ago it was there, until the end you pick. Nobody else does, the server included. You can stop it sooner.")
        }
        .sheet(isPresented: $newSubgroup) {
            TextSheet(title: "New subgroup", prompt: "Name", action: "Create", prose: true) { name in
                _ = await model.createGroup(name: name, parentGroupId: groupId)
            }
        }
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .members:
                MembersView(app: model, groupId: groupId) {
                    // Left: the group is gone from the list, and so is its screen.
                    self.destination = nil
                    dismiss()
                }
            case .invite:
                InviteView(app: model, groupId: groupId)
            case .settings:
                GroupSettingsView(app: model, groupId: groupId) {
                    // Deleted: the group is gone from the list, and so is its screen.
                    self.destination = nil
                    dismiss()
                }
            }
        }
        .task(id: model.revision) {
            screen.context.role = group?.role ?? ""
            screen.context.parentGroupId = group?.parentGroupId
            screen.seen = { [model] in await model.refreshUnread() }
            if holdsKeys {
                await screen.load()
            }
        }
        .safeAreaInset(edge: .bottom) {
            StatusFooter(model: model)
        }
    }

    @ViewBuilder private var section: some View {
        switch screen.section {
        case .timeline:
            TimelineView(screen: screen)
        case .chat:
            ChatView(chat: screen.chat)
        case .photos:
            PhotosView(photos: screen.photos)
        case .lists:
            ListsView(lists: screen.lists)
        case .notes:
            NotesView(notes: screen.notes)
        case .calendar:
            CalendarView(calendar: screen.calendar)
        case .polls:
            PollsView(polls: screen.polls)
        case .money:
            MoneyView(money: screen.money)
        case .places:
            PlacesView(places: screen.places)
        }
    }
}

/// The sections as a scrolling bar: one button each, the open one marked.
struct SectionBar: View {
    let sections: [GroupSection]
    let selected: GroupSection
    /// What is unread in a section, as the core counts it.
    let unread: (GroupSection) -> UInt32
    let open: (GroupSection) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sections) { section in
                        Button {
                            open(section)
                        } label: {
                            HStack(spacing: 6) {
                                Label(section.title, systemImage: section.systemImage)
                                    .font(.subheadline.weight(section == selected ? .semibold : .regular))
                                if unread(section) > 0 {
                                    Text("\(unread(section))")
                                        .font(.caption2.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor, in: Capsule())
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(section == selected ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(section == selected ? Color.accentColor : Color.primary)
                        .accessibilityLabel(section.title)
                        .accessibilityValue(unread(section) > 0 ? "\(unread(section)) new" : "")
                        .accessibilityAddTraits(section == selected ? [.isSelected, .isButton] : .isButton)
                        .id(section)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .onChange(of: selected) { _, section in
                withAnimation { proxy.scrollTo(section, anchor: .center) }
            }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}

/// The screen a group opens on: a subgroup that says it is a side chat
/// opens as one, anything else as a group with its sections. Every link
/// to a group leads here, so it does not matter which screen the link is on.
public struct GroupDestination: View {
    let model: AppModel
    let groupId: Uuid

    public init(model: AppModel, groupId: Uuid) {
        self.model = model
        self.groupId = groupId
    }

    public var body: some View {
        if model.groupKinds[groupId] == .chat, model.groups.first(where: { $0.id == groupId })?.parentGroupId != nil {
            SideChatScreen(app: model, groupId: groupId)
        } else {
            GroupScreen(model: model, groupId: groupId)
        }
    }
}
