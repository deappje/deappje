import DeappjeApp
import DeappjeCore
import SwiftUI

/// The screens a tap leads to, which a launch argument opens directly.
enum PreviewScreen: String {
    case album, photo, note, pool, expense, tickets, venue, members, invite, settings, device, approvals, mirror
}

/// The calendar mirror against the simulator's real calendar: turns it on
/// for the seeded group through EventKit, reads the copies back, says how
/// many there are, and takes the group's calendar away again. What the
/// unit tests do over a memory calendar, done once over the real one.
struct PreviewMirror: View {
    let model: AppModel
    let groupId: Uuid
    @State private var status = "Asking for the calendar"
    @State private var titles: [String] = []

    var body: some View {
        List {
            Text(status)
                .accessibilityIdentifier("mirror-status")
            ForEach(Array(titles.enumerated()), id: \.offset) { _, title in
                Text(title)
            }
        }
        .navigationTitle("Calendar mirror")
        .task {
            let device = EventKitCalendar(preferences: DefaultsPreferenceStore())
            let mirror = CalendarMirror(core: model.core, device: device, preferences: model.preferences)
            guard await mirror.turnOn(groupId, title: "Weekend crew") else {
                status = "Refused: \(mirror.lastError ?? "")"
                return
            }
            if let problem = mirror.lastError {
                status = "Failed: \(problem)"
                return
            }
            let copies = await device.events(of: groupId)
            titles = copies.sorted { ($0.start, $0.key) < ($1.start, $1.key) }.map { "\($0.title)\($0.allDay ? ", all day" : "")" }
            await mirror.turnOff(groupId)
            let left = await device.events(of: groupId)
            status = "Mirrored \(copies.count), then removed: \(left.count) left"
        }
    }
}

/// One of those screens over the seeded group.
struct PreviewDestination: View {
    let model: AppModel
    let groupId: Uuid
    let screen: PreviewScreen
    @State private var ready = false
    @State private var photos: PhotosModel
    @State private var notes: NotesModel
    @State private var money: MoneyModel
    @State private var places: PlacesModel
    @State private var invite: InviteModel

    init(model: AppModel, groupId: Uuid, screen: PreviewScreen) {
        self.model = model
        self.groupId = groupId
        self.screen = screen
        let context = model.context(for: groupId)
        _photos = State(initialValue: PhotosModel(context: context))
        _notes = State(initialValue: NotesModel(context: context))
        _money = State(initialValue: MoneyModel(context: context))
        _places = State(initialValue: PlacesModel(context: context))
        _invite = State(initialValue: InviteModel(context: context))
    }

    var body: some View {
        Group {
            if ready {
                destination
            } else {
                ProgressView()
            }
        }
        .task {
            await photos.load()
            await notes.load()
            await money.load()
            await money.loadMembers()
            await places.load()
            if screen == .invite {
                _ = try? await invite.create()
            }
            ready = true
        }
    }

    @ViewBuilder private var destination: some View {
        switch screen {
        case .album:
            if let album = photos.albums.last {
                AlbumView(photos: photos, albumId: album.id)
            }
        case .photo:
            if let album = photos.albums.last, let photo = photos.photos(in: album.id).first {
                PhotoPage(model: photos, photoId: photo.id, albumId: album.id)
            }
        case .note:
            if let note = notes.notes.last {
                NoteEditorView(notes: notes, noteId: note.id)
            }
        case .pool:
            PoolView(money: money, poolId: money.generalPoolId)
        case .expense:
            if let expense = money.expenses(in: money.generalPoolId).first {
                ExpenseDetailView(money: money, expenseId: expense.id)
            }
        case .venue:
            if let venue = places.venues.last {
                VenueView(places: places, venueId: venue.id)
            }
        case .members:
            MembersView(app: model, groupId: groupId)
        case .invite:
            InviteView(invite: invite)
        case .settings:
            GroupSettingsView(app: model, groupId: groupId)
        case .device:
            ThisDeviceView(model: model)
        case .approvals:
            RootView(model: model)
        case .mirror:
            PreviewMirror(model: model, groupId: groupId)
        case .tickets:
            if let pool = money.pools.last, let expense = money.expenses(in: pool.id).first {
                ExpenseDetailView(money: money, expenseId: expense.id)
            }
        }
    }
}
