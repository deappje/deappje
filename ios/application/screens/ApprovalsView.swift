import DeappjeCore
import SwiftUI

/// The key requests this device may approve (docs/01-deappje/02-device.md):
/// each with the requesting device's fingerprint, and whether the invite it
/// came through vouches for it. A device no invite vouches for is approved
/// by its QR or its pasted code, which carry a secret of its own; a
/// subgroup's request from a device in the parent group by a tap, after
/// the person compared the code with what the other screen shows.
struct ApprovalsView: View {
    @Bindable var model: AppModel
    @State private var scanning = false
    @State private var pasting = false

    var body: some View {
        List {
            Section {
                if QRScanner.isAvailable {
                    Button("Scan a device's QR", systemImage: "qrcode.viewfinder") { scanning = true }
                }
                Button("Paste a device's code", systemImage: "doc.on.clipboard") { pasting = true }
                if let result = model.pairingResult {
                    Text(result)
                        .font(.callout)
                }
            } header: {
                Text("Pair a device")
            } footer: {
                Text("A device shows its QR under This device. Scanning it approves that device for every group it asked for. The QR carries a secret of that device: scan it off its screen, and pass its text along only where nobody else reads it.")
            }
            Section {
                LabeledContent("This device's code") {
                    Text(model.fingerprint)
                        .font(.body.monospaced())
                }
            } footer: {
                Text("Another member reads this code off your screen to approve this device.")
            }
            Section("Waiting for your approval") {
                if model.pending.isEmpty {
                    Text("Nothing to approve")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.pending, id: \.requestId) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.groupNames[request.groupId] ?? "Group")
                            .font(.headline)
                        Text("\(request.platform) device of \(String(request.userId.prefix(8)))")
                            .font(.subheadline)
                        Text(request.fingerprint)
                            .font(.body.monospaced())
                        switch request.advice {
                        case .invite:
                            Label("Came through your invite link", systemImage: "checkmark.seal")
                                .font(.caption)
                                .foregroundStyle(.green)
                        case .mismatch:
                            Label("The invite tag does not match: do not approve", systemImage: "xmark.octagon")
                                .font(.caption)
                                .foregroundStyle(.red)
                        case .compare:
                            Label("Compare the code with the other screen", systemImage: "eye")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        case .pair:
                            Label("No invite vouches for it: scan its QR or paste its code above", systemImage: "qrcode.viewfinder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Approve") {
                            Task { await model.approve(request) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(request.advice == .mismatch || request.advice == .pair)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Approvals")
        .fullScreenCover(isPresented: $scanning) {
            NavigationStack {
                QRScanner { text in
                    scanning = false
                    if let text {
                        Task { await model.pair(scanned: text) }
                    }
                }
                .ignoresSafeArea()
                .navigationTitle("Scan a device's QR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { scanning = false }
                    }
                }
            }
        }
        .sheet(isPresented: $pasting) {
            TextSheet(title: "A device's code", prompt: "deappje://pair/...", action: "Approve") { text in
                await model.pair(scanned: text)
            }
        }
        .refreshable { await model.refreshPending() }
        .task { await model.refreshPending() }
        .safeAreaInset(edge: .bottom) {
            StatusFooter(model: model)
        }
    }
}
