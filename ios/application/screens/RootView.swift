import SwiftUI

/// The screen for the session's state.
public struct RootView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        switch model.screen {
        case .starting:
            ProgressView("deappje")
        case .signIn:
            SignInView(model: model)
        case .groups:
            NavigationStack {
                GroupsView(model: model)
            }
            .sharingNotice(model)
            .environment(model)
        }
    }
}

/// While this phone shares its position, on every screen: with whom and
/// until when, and the way to stop; and why it is not shared where the
/// person asked and the permission said no.
struct SharingNotice: View {
    let model: AppModel

    var body: some View {
        let lines = model.sharingLines
        let problem = model.positions.problem
        if !lines.isEmpty || problem != nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(lines) { line in
                    HStack(spacing: 10) {
                        Label(line.text, systemImage: "location.fill")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Stop") {
                            Task { await model.positions.stop(in: line.groupId) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityLabel("Stop sharing your location with \(line.groupName)")
                        .accessibilityIdentifier("stop-sharing")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("sharing-notice")
                }
                if let problem {
                    HStack(alignment: .top, spacing: 10) {
                        Label(problem, systemImage: "location.slash")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss", systemImage: "xmark") { model.positions.problem = nil }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    .accessibilityIdentifier("sharing-problem")
                }
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.bar, ignoresSafeAreaEdges: .bottom)
        }
    }
}

extension View {
    /// The sharing notice under every screen of a navigation stack. Below
    /// the stack, not inset into it: a stack does not hand an inset from
    /// outside to its screens, and a composer at a screen's foot would end
    /// up under the notice.
    public func sharingNotice(_ model: AppModel) -> some View {
        modifier(SharingNoticeBelow(model: model))
    }
}

/// The screens, then the notice under them.
private struct SharingNoticeBelow: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            SharingNotice(model: model)
        }
    }
}

/// The last error, under the content, until the next thing goes right.
struct ErrorBanner: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(.red, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal)
        }
    }
}

/// What the sync says, under the content: the offline state while the
/// server is away, and the last error until something goes right again.
struct StatusFooter: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            if let note = model.offlineNote {
                Label(note, systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal)
                    .accessibilityLabel("Offline")
                    .accessibilityHint(note.replacingOccurrences(of: "Offline. ", with: ""))
            }
            ErrorBanner(message: model.lastError)
        }
    }
}
