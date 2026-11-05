import DeappjeCore
import SwiftUI

/// One group: its title, under it the scrolling bar of sections in their
/// fixed order (docs/01-deappje/07-shells.md, "Screen map"), and the open
/// section. A device without the group's keys sees its code instead.
struct GroupScreen: View {
    @Bindable var model: AppModel
    let groupId: Uuid
    @State private var screen: GroupScreenModel
    @State private var inviteLink: String?

    init(model: AppModel, groupId: Uuid) {
        self.model = model
        self.groupId = groupId
        _screen = State(initialValue: GroupScreenModel(context: model.context(for: groupId)))
    }

    private var group: GroupView? {
        model.groups.first { $0.id == groupId }
    }

    private var holdsKeys: Bool {
        group?.holdsKeys ?? false
    }

    var body: some View {
        VStack(spacing: 0) {
            if holdsKeys {
                SectionBar(sections: screen.sections, selected: screen.section) { section in
                    Task { await screen.open(section) }
                }
                Divider()
                ErrorBanner(message: screen.model(for: screen.section).lastError)
                    .padding(.top, 6)
                section
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Waiting for approval", systemImage: "key")
                } description: {
                    Text("A member of this group approves this device by comparing its code:\n\(model.fingerprint)")
                        .font(.body.monospaced())
                }
            }
        }
        .navigationTitle(model.groupNames[groupId] ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if holdsKeys {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Invite", systemImage: "person.badge.plus") {
                        Task {
                            if let link = await model.createInvite(groupId: groupId) {
                                UIPasteboard.general.string = link
                                inviteLink = link
                            }
                        }
                    }
                }
            }
        }
        .task(id: model.revision) {
            screen.context.role = group?.role ?? ""
            await screen.load()
        }
        .safeAreaInset(edge: .bottom) {
            StatusFooter(model: model)
        }
        .alert("Invite link copied", isPresented: Binding(get: { inviteLink != nil }, set: { if !$0 { inviteLink = nil } })) {
            Button("OK") { inviteLink = nil }
        } message: {
            Text(inviteLink ?? "")
        }
    }

    @ViewBuilder private var section: some View {
        switch screen.section {
        case .timeline:
            TimelineView(timeline: screen.timeline)
        case .chat:
            TitleList(titles: screen.chat.messages.map { $0.body.message?.text ?? "" }, empty: "No messages yet")
        case .photos:
            TitleList(titles: screen.photos.albums.map { $0.body.album?.title ?? "" }, empty: "No albums yet")
        case .lists:
            TitleList(titles: screen.lists.lists.map { $0.body.todoList?.title ?? "" }, empty: "No lists yet")
        case .notes:
            TitleList(titles: screen.notes.notes.map { $0.body.note?.title ?? "" }, empty: "No notes yet")
        case .calendar:
            TitleList(titles: screen.calendar.events.map { $0.body.event?.title ?? "" }, empty: "No events yet")
        case .polls:
            TitleList(titles: screen.polls.polls.map { $0.body.poll?.question ?? "" }, empty: "No polls yet")
        case .money:
            TitleList(titles: screen.money.pools.map { $0.body.expensePool?.title ?? "" }, empty: "No pools yet")
        case .places:
            TitleList(titles: screen.places.venues.map { $0.body.venue?.name ?? "" }, empty: "No places yet")
        }
    }
}

/// The sections as a scrolling bar: one button each, the open one marked.
struct SectionBar: View {
    let sections: [GroupSection]
    let selected: GroupSection
    let open: (GroupSection) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sections) { section in
                        Button {
                            open(section)
                        } label: {
                            Label(section.title, systemImage: section.systemImage)
                                .font(.subheadline.weight(section == selected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(section == selected ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(section == selected ? Color.accentColor : Color.primary)
                        .accessibilityLabel(section.title)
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
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}

/// A section's list by title alone, until the section has its own screen.
struct TitleList: View {
    let titles: [String]
    let empty: String

    var body: some View {
        List {
            if titles.isEmpty {
                Text(empty)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(titles.enumerated()), id: \.offset) { _, title in
                Text(title)
            }
        }
        .listStyle(.plain)
    }
}
