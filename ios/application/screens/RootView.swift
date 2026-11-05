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
            .environment(model)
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
            if model.offline {
                Label("Offline. What you write is kept and sent when the connection is back.", systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal)
                    .accessibilityLabel("Offline")
                    .accessibilityHint("What you write is kept and sent when the connection is back.")
            }
            ErrorBanner(message: model.lastError)
        }
    }
}
