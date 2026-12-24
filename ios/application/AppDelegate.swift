import DeappjeShell
import Foundation
import os
import UIKit

/// What only a UIApplicationDelegate receives: the push token and the
/// silent pushes. It owns the app's one model, because a silent push can
/// launch the app in the background, where no scene and so no SwiftUI
/// view ever comes up to make one.
@MainActor
public final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The app's model: over the production seams, unless a test gave one.
    public private(set) lazy var model: AppModel = AppModel(
        core: AppCore.open(), browser: WebAuthenticationBrowser(), preferences: Preferences(store: DefaultsPreferenceStore()),
        pinned: try? FileStorage.applicationSupport(name: "tickets"), deviceCalendar: EventKitCalendar(preferences: DefaultsPreferenceStore()),
        positionSource: CoreLocationPositions()
    )
    /// The launch's restore of the kept session; a push that arrives
    /// before it is through waits for it.
    private var starting: Task<Void, Never>?
    private let log = Logger(subsystem: "nl.deappje.app", category: "push")

    public override init() {
        super.init()
    }

    /// A delegate over a model a test made.
    public convenience init(model: AppModel) {
        self.init()
        self.model = model
    }

    public func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Asking for a token needs no permission: a silent push shows
        // nothing. On a build without the `aps-environment` entitlement
        // (the simulator's ad-hoc one) the system answers with an error,
        // which `didFailToRegister...` notes; the app runs on without push.
        model.registerForPush = { application.registerForRemoteNotifications() }
        // Launched by a push, the app is in the background: the session is
        // restored and the device registered, but the foreground's timer
        // is not started.
        let foreground = application.applicationState != .background
        starting = Task { [model] in await model.start(activate: foreground) }
        return true
    }

    public func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await registered(deviceToken: deviceToken) }
    }

    public func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // The simulator's build has no APNs entitlement, and a phone without
        // a network has no token yet: the foreground sync and the timer
        // carry the app meanwhile.
        log.info("no push token: \(error.localizedDescription, privacy: .public)")
    }

    /// The background notification entry: a silent push (`content-available`)
    /// wakes the app here.
    public func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await received(userInfo: userInfo)
    }

    /// APNs gave a token: the core hands it to the server.
    public func registered(deviceToken: Data) async {
        await starting?.value
        await model.pushToken(deviceToken)
    }

    /// A push arrived: the dispatcher makes the call its reason names.
    /// Anything that is no wake-up of this app's is nothing to it.
    public func received(userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await starting?.value
        switch await WakeUpDispatcher(target: model).dispatch(userInfo: userInfo) {
        case .handled:
            return .newData
        case .ignored, .malformed:
            return .noData
        }
    }
}
