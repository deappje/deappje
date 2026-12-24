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
///     xcrun simctl launch booted nl.deappje.preview -state offline
///     xcrun simctl launch booted nl.deappje.preview -state refused
///     xcrun simctl launch booted nl.deappje.preview -screen members -state sharing
///     xcrun simctl launch booted nl.deappje.preview -section chat -watch yes
///
/// `-section` opens the group on that section, `-screen` one of the
/// screens a tap leads to (`PreviewScreen`); without either, the groups
/// list. `-as viewer` signs in as the member who only reads. `-state
/// offline` starts the app again with the server away, on what the phone
/// holds; `-state refused` has the server refuse what was written while
/// away, so the groups list tells it; `-state sharing` has Bob share his
/// position, so the members screen shows it. The positioning is the
/// phone's own (CoreLocation, the simulator's simulated location), and
/// from the seed on the core's clock is the simulator's, so a share ends
/// on time. `-watch yes` says at the top what Bob's phone receives of the
/// signed-in member's position, to see the positions arrive.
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
    @State private var watched: PreviewSeed.Seeded?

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
                .sharingNotice(model)
                .environment(model)
                .previewWatch(watched, model: model)
            } else if let model, let group, let section {
                NavigationStack {
                    GroupScreen(model: model, groupId: group, section: section)
                }
                .sharingNotice(model)
                .environment(model)
                .previewWatch(watched, model: model)
            } else if let model {
                RootView(model: model)
                    .previewWatch(watched, model: model)
            } else {
                ProgressView("Making a group")
            }
        }
        .task {
            do {
                let world = World(seed: 42, nowMs: Int64(Date().timeIntervalSince1970 * 1000) - 3 * hourMs)
                let seeded = try await PreviewSeed.make(world)
                PreviewSeed.followRealTime(world)
                // `-as viewer` looks at the same group as one who only reads.
                var phone = UserDefaults.standard.string(forKey: "as") == "viewer" ? seeded.viewer : seeded.me
                let state = UserDefaults.standard.string(forKey: "state")
                if state == "offline" {
                    // The app opened again with no server to ask.
                    world.server.setOffline(offline: true)
                    phone = world.restarted(phone)
                }
                let model = AppModel(core: phone.core, browser: NoBrowser(), positionSource: CoreLocationPositions(), clock: world.clock)
                await model.start()
                model.deactivated()
                if state == "refused" {
                    try await PreviewSeed.refuse(world, seeded, model)
                }
                if state == "sharing" {
                    try await PreviewSeed.share(world, seeded, model)
                }
                if UserDefaults.standard.string(forKey: "watch") == "yes" {
                    watched = seeded
                }
                group = seeded.group
                self.model = model
            } catch {
                failure = "The preview could not be made: \(error)"
            }
        }
    }
}
