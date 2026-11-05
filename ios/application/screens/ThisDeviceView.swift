import DeappjeCore
import SwiftUI

/// This device: the QR a holder scans to approve it (what it says is the
/// core's `pairingCode`), its code to compare by eye, the upload quality
/// its photos leave at, signing out.
public struct ThisDeviceView: View {
    @Bindable var model: AppModel
    @State private var signingOut = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                if !model.pairingCode.isEmpty, let qr = QRCode.image(for: model.pairingCode, scale: 6) {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 240)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement()
                        .accessibilityLabel("QR code that pairs this device")
                }
                LabeledContent("Code") {
                    Text(model.fingerprint)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
            } header: {
                Text("This device's code")
            } footer: {
                Text("To let this device read a group you are in, someone who already can scans the QR from Approvals on their phone, or compares the code with the one their screen shows.")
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
                ExportButton(title: "Export everything") { await model.core.exportAll() }
            } footer: {
                Text("Every group this phone holds as one file, to read without the app: the backup, since the server keeps nothing for long. The full-size photos and files are not in it.")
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
