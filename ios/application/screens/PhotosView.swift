import DeappjeCore
import SwiftUI

/// A group's albums, each a tile with its cover and title.
struct PhotosView: View {
    @Bindable var photos: PhotosModel
    @State private var creating = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(photos.albums, id: \.id) { album in
                    NavigationLink {
                        AlbumView(photos: photos, albumId: album.id)
                    } label: {
                        AlbumTile(title: PhotosModel.title(of: album), cover: photos.cover(of: album))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .overlay {
            if photos.albums.isEmpty {
                ContentUnavailableView("No albums yet", systemImage: "photo.on.rectangle", description: Text("Make an album and add photos to it."))
            }
        }
        .refreshable { await photos.settle() }
        .toolbar {
            if photos.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New album", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            TextSheet(title: "New album", prompt: "Title", action: "Create", prose: true) { title in
                _ = try? await photos.createAlbum(title: title)
            }
        }
    }
}

/// An album as the grid shows it: the cover it names, or none, and its
/// title under it.
private struct AlbumTile: View {
    let title: String
    let cover: ObjectView?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // A square whatever the cover's shape: the cover fills it.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let cover {
                        ThumbnailView(photo: cover)
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                            .overlay {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Album \(title)")
        .accessibilityAddTraits(.isButton)
    }
}

/// One album: its photos as a grid, the way to add more, its title and
/// its delete.
public struct AlbumView: View {
    @Bindable var photos: PhotosModel
    let albumId: Uuid
    @State private var renaming = false
    @State private var deleting = false
    @State private var adding = false
    @Environment(\.dismiss) private var dismiss

    public init(photos: PhotosModel, albumId: Uuid) {
        self.photos = photos
        self.albumId = albumId
    }

    private var album: ObjectView? {
        photos.snapshot[albumId]
    }

    public var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
                ForEach(photos.photos(in: albumId), id: \.id) { photo in
                    NavigationLink {
                        PhotoPage(model: photos, photoId: photo.id, albumId: albumId)
                    } label: {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { ThumbnailView(photo: photo) }
                            .clipped()
                            .overlay(alignment: .topTrailing) {
                                if album?.body.album?.coverPhotoId == photo.id {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                        .padding(4)
                                        .accessibilityLabel("The album's cover")
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            ErrorBanner(message: photos.lastError)
        }
        .overlay {
            if photos.photos(in: albumId).isEmpty {
                ContentUnavailableView("No photos yet", systemImage: "photo", description: Text("Add photos from your library or the camera."))
            }
        }
        .navigationTitle(album.map(PhotosModel.title(of:)) ?? "Album")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if photos.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    if adding {
                        ProgressView()
                            .accessibilityLabel("Adding photos")
                    } else {
                        AttachPhotoMenu { files in
                            adding = true
                            for file in files {
                                if let image = try? await photos.prepare(file) {
                                    _ = try? await photos.addPhoto(image, to: albumId)
                                }
                            }
                            adding = false
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Rename", systemImage: "pencil") { renaming = true }
                        Button("Delete album", systemImage: "trash", role: .destructive) { deleting = true }
                    } label: {
                        Label("Album", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $renaming) {
            EditTextSheet(title: "Rename album", prompt: "Title", text: album.map(PhotosModel.title(of:)) ?? "") { title in
                try? await photos.rename(albumId, title: title)
            }
        }
        .confirmationDialog("Delete this album and its photos?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete album", role: .destructive) {
                Task {
                    try? await photos.delete(albumId)
                    dismiss()
                }
            }
        }
    }
}

/// One photo full size: fetched and decrypted by the core, its thumbnail
/// shown meanwhile; under it the caption, the reactions and the comments.
public struct PhotoPage: View {
    let model: SectionModel
    let photoId: Uuid
    /// The album the photo is shown in, where it can be made the cover.
    let albumId: Uuid?
    @State private var full: UIImage?
    @State private var failed = false
    /// Set when the server no longer keeps the file: what was done about it.
    @State private var gone: FileGone?
    @Environment(AppModel.self) private var app: AppModel?
    @State private var captioning = false
    @Environment(\.dismiss) private var dismiss

    public init(model: SectionModel, photoId: Uuid, albumId: Uuid? = nil) {
        self.model = model
        self.photoId = photoId
        self.albumId = albumId
    }

    private var photo: ObjectView? {
        model.snapshot[photoId]
    }

    private var caption: String {
        photo?.body.photo?.caption ?? ""
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Group {
                    if let full {
                        Image(uiImage: full)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel(caption.isEmpty ? "Photo" : "Photo: \(caption)")
                    } else if let photo {
                        ThumbnailView(photo: photo)
                            .scaledToFit()
                            .overlay {
                                if !failed {
                                    ProgressView()
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity)
                if failed {
                    Label(gone?.text ?? "The full size could not be fetched.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
                if let photo {
                    VStack(alignment: .leading, spacing: 8) {
                        if !caption.isEmpty {
                            Text(caption)
                        }
                        ObjectByline(object: photo, author: model.authorName(photo), marksEdits: false)
                        FeedbackView(model: model, target: photo.id)
                    }
                    .padding(.horizontal)
                }
                ErrorBanner(message: model.lastError)
            }
        }
        .navigationTitle("Photo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.context.canWrite, photo != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(caption.isEmpty ? "Add a caption" : "Edit caption", systemImage: "text.bubble") { captioning = true }
                        if let albumId, let photos = model as? PhotosModel {
                            Button("Use as album cover", systemImage: "star") {
                                Task { try? await photos.setCover(of: albumId, to: photoId) }
                            }
                        }
                        Button("Delete photo", systemImage: "trash", role: .destructive) {
                            Task {
                                try? await model.delete(photoId)
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Photo", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        // Fetched when the photo names its file, and again after every
        // sync while it is not there: a file the server let go comes back
        // once another phone has put it back.
        .task(id: FullSizeFetch(file: photo?.body.photo?.full, revision: full == nil ? app?.revision : nil)) {
            guard full == nil else { return }
            do {
                if let data = try await model.fullImage(of: photoId), let image = UIImage(data: data) {
                    full = image
                    failed = false
                    gone = nil
                } else {
                    failed = photo?.body.photo?.full != nil
                }
            } catch let missing as FileGone {
                failed = true
                gone = missing
            } catch {
                failed = true
                gone = nil
            }
        }
        .sheet(isPresented: $captioning) {
            EditTextSheet(title: "Caption", prompt: "Caption", text: caption, allowEmpty: true) { text in
                try? await model.setCaption(photoId, caption: text)
            }
        }
    }
}

/// What a photo's full size is fetched for: the file it names, and the
/// sync count while it is still missing.
private struct FullSizeFetch: Equatable {
    let file: FileRef?
    let revision: Int?
}
