import Foundation
import os
import UIKit

/// What only a UIApplicationDelegate receives: the push token and the
/// silent pushes. It hands both to the model the app gave it.
@MainActor
public final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Set by the app before the first push can arrive.
    public var model: AppModel?
    private let log = Logger(subsystem: "nl.deappje.app", category: "push")

    public func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await model?.pushToken(deviceToken) }
    }

    public func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // The simulator has no APNs, and a phone without a network has none
        // yet: the foreground sync and the timer carry the app meanwhile.
        log.info("no push token: \(error.localizedDescription)")
    }

    /// The background notification entry: a silent push (`content-available`)
    /// wakes the app here, and the dispatcher makes the call its reason
    /// names. Anything else is nothing to this app.
    public func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let model else { return .noData }
        switch await WakeUpDispatcher(target: model).dispatch(userInfo: userInfo) {
        case .handled:
            return .newData
        case .ignored, .malformed:
            return .noData
        }
    }
}
