import DeappjeApp
import DeappjeCore
import SwiftUI

/// The screens a tap leads to, which a launch argument opens directly.
enum PreviewScreen: String {
    case album, photo, note
}

/// One of those screens over the seeded group.
struct PreviewDestination: View {
    let model: AppModel
    let groupId: Uuid
    let screen: PreviewScreen
    @State private var ready = false
    @State private var photos: PhotosModel
    @State private var notes: NotesModel

    init(model: AppModel, groupId: Uuid, screen: PreviewScreen) {
        self.model = model
        self.groupId = groupId
        self.screen = screen
        let context = model.context(for: groupId)
        _photos = State(initialValue: PhotosModel(context: context))
        _notes = State(initialValue: NotesModel(context: context))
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
        }
    }
}
