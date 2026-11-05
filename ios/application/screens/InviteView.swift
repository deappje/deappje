import DeappjeCore
import SwiftUI

/// An invite: the role it gives, how long it holds, how often it can be
/// used; then the link, its QR, the share sheet and a copy.
public struct InviteView: View {
    @State private var invite: InviteModel
    @State private var busy = false
    @State private var copied = false

    public init(app: AppModel, groupId: Uuid) {
        _invite = State(initialValue: InviteModel(context: app.context(for: groupId)))
    }

    public init(invite: InviteModel) {
        _invite = State(initialValue: invite)
    }

    public var body: some View {
        @Bindable var invite = invite
        Form {
            Section {
                Picker("Joins as", selection: $invite.role) {
                    ForEach(MembersModel.roles.reversed(), id: \.self) { role in
                        Text(MembersModel.title(of: role)).tag(role)
                    }
                }
                Picker("Expires", selection: $invite.expiry) {
                    ForEach(InviteModel.Expiry.allCases) { expiry in
                        Text(expiry.title).tag(expiry)
                    }
                }
                Picker("Can be used", selection: $invite.maxUses) {
                    ForEach(InviteModel.useChoices, id: \.self) { uses in
                        Text(uses == 0 ? "As often as you like" : uses == 1 ? "Once" : "\(uses) times").tag(uses)
                    }
                }
                Button {
                    busy = true
                    Task {
                        _ = try? await invite.create()
                        busy = false
                        copied = false
                    }
                } label: {
                    Text(invite.link == nil ? "Make the link" : "Make another link")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || !invite.canInvite)
            } footer: {
                if let problem = invite.lastError {
                    Text(problem)
                        .foregroundStyle(.red)
                } else if !invite.canInvite {
                    Text("Only an admin of the group makes an invite.")
                } else {
                    Text("Whoever opens the link joins the group. A member still approves their device before it can read anything.")
                }
            }
            if let link = invite.link {
                Section("The invite") {
                    if let qr = invite.qr {
                        Image(decorative: qr, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 240)
                            .frame(maxWidth: .infinity)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityElement()
                            .accessibilityLabel("QR code of the invite link")
                    }
                    Text(link)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    if let url = URL(string: link) {
                        ShareLink(item: url) {
                            Label("Share the link", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button(copied ? "Copied" : "Copy the link", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = link
                        copied = true
                    }
                }
            }
        }
        .navigationTitle("Invite")
        .navigationBarTitleDisplayMode(.inline)
    }
}
