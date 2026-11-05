import DeappjeApp
import DeappjeCore
import SwiftUI

/// The screens a tap leads to, which a launch argument opens directly.
enum PreviewScreen: String {
    case album, photo, note, pool, expense, tickets, venue, members, invite, settings, device, approvals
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
        case .tickets:
            if let pool = money.pools.last, let expense = money.expenses(in: pool.id).first {
                ExpenseDetailView(money: money, expenseId: expense.id)
            }
        }
    }
}
