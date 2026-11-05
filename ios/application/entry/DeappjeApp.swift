import DeappjeApp
import DeappjeShell
import SwiftUI

/// The app: the one model the app delegate owns (it is there for a push
/// before any scene is), drawn by the root view, and the schedule that
/// follows the scene: a sync on every activation, every 30 s while
/// active, nothing in the background but what a push wakes.
@main
struct DeappjeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: delegate.model)
                .onOpenURL { url in
                    Task { await delegate.model.open(url) }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        Task { await delegate.model.activated() }
                    case .background:
                        delegate.model.deactivated()
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
