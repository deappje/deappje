import DeappjeCore
import SwiftUI

/// This device: the code a member compares to approve it, as text and as
/// a QR; the upload quality its photos leave at; signing out.
public struct ThisDeviceView: View {
    @Bindable var model: AppModel
    @State private var signingOut = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                if let qr = QRCode.image(for: model.fingerprint) {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 200)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement()
                        .accessibilityLabel("QR code of this device's code")
                }
                LabeledContent("Code") {
                    Text(model.fingerprint)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
            } header: {
                Text("This device's code")
            } footer: {
                Text("A member of a group you joined compares this code with the one their screen shows before they approve this device.")
            }
            Section {
                Picker("Upload quality", selection: Binding(get: { model.preferences.uploadQuality }, set: { model.preferences.uploadQuality = $0 })) {
                    ForEach(UploadQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
            } header: {
                Text("Photos")
            } footer: {
                Text("\(model.preferences.uploadQuality.detail) A group can have its own in its settings.")
            }
            Section {
                LabeledContent("Device") {
                    Text(model.deviceId)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent("Server", value: Deployment.environment)
            }
            Section {
                Button("Sign out", role: .destructive) { signingOut = true }
            } footer: {
                Text("What this phone holds stays on it; signing in again brings it back.")
            }
        }
        .navigationTitle("This device")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of deappje on this phone?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task { await model.signOut() }
            }
        }
    }
}
