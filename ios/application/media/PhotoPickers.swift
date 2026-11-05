import PhotosUI
import SwiftUI
import UIKit

/// The ways to add a picture: the photo library through the system's
/// picker (which needs no permission, the person picks and the app gets
/// only that), and the camera where the device has one (the simulator has
/// none). What comes back is the file's bytes; the resize is the caller's.
struct AttachPhotoMenu: View {
    /// How many pictures one visit to the library may bring.
    var limit = 10
    let picked: ([Data]) async -> Void
    @State private var items: [PhotosPickerItem] = []
    @State private var library = false
    @State private var camera = false

    var body: some View {
        Menu {
            Button("Photo library", systemImage: "photo.on.rectangle") { library = true }
            if CameraPicker.isAvailable {
                Button("Take a photo", systemImage: "camera") { camera = true }
            }
        } label: {
            Label("Add photos", systemImage: "photo.badge.plus")
                .labelStyle(.iconOnly)
                .font(.title3)
        }
        // `compatible` has the system hand over a JPEG where the library
        // holds a HEIC, which the other shells could not show.
        .photosPicker(isPresented: $library, selection: $items, maxSelectionCount: limit, matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: items) { _, chosen in
            guard !chosen.isEmpty else { return }
            items = []
            Task {
                var files: [Data] = []
                for item in chosen {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        files.append(data)
                    }
                }
                await picked(files)
            }
        }
        .fullScreenCover(isPresented: $camera) {
            CameraPicker { data in
                camera = false
                if let data {
                    Task { await picked([data]) }
                }
            }
            .ignoresSafeArea()
        }
    }
}

/// The system camera, for one picture.
struct CameraPicker: UIViewControllerRepresentable {
    /// Whether this device has a camera the app may open: false on the
    /// simulator, where the button is not shown.
    static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    /// The picture as JPEG, or nil when the person closed the camera.
    let done: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = CameraPicker.isAvailable ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(done: done)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let done: (Data?) -> Void

        init(done: @escaping (Data?) -> Void) {
            self.done = done
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95))
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            done(nil)
        }
    }
}

/// The pictures picked for something not sent yet, each with a way to
/// take it off again.
struct AttachmentStrip: View {
    @Binding var attachments: [PreparedImage]

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(attachments.enumerated()), id: \.offset) { index, image in
                        ZStack(alignment: .topTrailing) {
                            if let preview = UIImage(data: image.thumbnail) {
                                Image(uiImage: preview)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .accessibilityLabel("Picture \(index + 1) to send")
                            }
                            Button("Remove picture \(index + 1)", systemImage: "xmark.circle.fill") {
                                attachments.remove(at: index)
                            }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.white, .black.opacity(0.6))
                            .offset(x: 6, y: -6)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
        }
    }
}
