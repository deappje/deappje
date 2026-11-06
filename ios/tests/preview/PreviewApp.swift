import DeappjeApp
import DeappjeCore
import SwiftUI
import TestSupport

/// The app's screens over the core's in-memory server, with a group that
/// has something in every section: what a person looks at while working
/// on a screen, with no network, no sign-in and no account. Never shipped
/// (testonly); `ios/README.md`, "Looking at the screens".
///
///     xcrun simctl launch booted nl.deappje.preview -section chat
///     xcrun simctl launch booted nl.deappje.preview -screen album
///     xcrun simctl launch booted nl.deappje.preview -section lists -as viewer
///
/// `-section` opens the group on that section, `-screen` one of the
/// screens a tap leads to (`PreviewScreen`); without either, the groups
/// list. `-as viewer` signs in as the member who only reads.
@main
struct PreviewApp: App {
    var body: some Scene {
        WindowGroup {
            PreviewRoot()
        }
    }
}

/// A browser the preview never opens.
private struct NoBrowser: LoginBrowser {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        throw LoginError.cancelled
    }
}

struct PreviewRoot: View {
    @State private var model: AppModel?
    @State private var group: Uuid?
    @State private var failure: String?

    private var section: GroupSection? {
        UserDefaults.standard.string(forKey: "section").flatMap(GroupSection.init(name:))
    }

    private var screen: PreviewScreen? {
        UserDefaults.standard.string(forKey: "screen").flatMap(PreviewScreen.init(rawValue:))
    }

    var body: some View {
        Group {
            if let failure {
                Text(failure)
                    .padding()
            } else if let model, let group, let screen {
                NavigationStack {
                    PreviewDestination(model: model, groupId: group, screen: screen)
                }
                .environment(model)
            } else if let model, let group, let section {
                NavigationStack {
                    GroupScreen(model: model, groupId: group, section: section)
                }
                .environment(model)
            } else if let model {
                RootView(model: model)
            } else {
                ProgressView("Making a group")
            }
        }
        .task {
            do {
                let world = World(seed: 42, nowMs: Int64(Date().timeIntervalSince1970 * 1000) - 3 * hourMs)
                let seeded = try await PreviewSeed.make(world)
                // `-as viewer` looks at the same group as one who only reads.
                let phone = UserDefaults.standard.string(forKey: "as") == "viewer" ? seeded.viewer : seeded.me
                let model = AppModel(core: phone.core, browser: NoBrowser())
                await model.start()
                model.deactivated()
                group = seeded.group
                self.model = model
            } catch {
                failure = "The preview could not be made: \(error)"
            }
        }
    }
}
