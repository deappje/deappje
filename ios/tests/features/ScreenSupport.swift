import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// A browser no test opens: the sign-in is cancelled.
struct NoBrowser: LoginBrowser {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        throw LoginError.cancelled
    }
}

/// The app's model over a phone of the world, started as the app starts it
/// (the kept session restored, the device registered, one sync), its timer
/// stopped so a test decides when a sync runs.
@MainActor
func appModel(_ phone: Phone) async -> AppModel {
    let model = AppModel(core: phone.core, browser: NoBrowser())
    await model.start()
    model.deactivated()
    return model
}

/// The models of a group's screens over a phone, without the app's model:
/// the sync after a write is the core's own.
@MainActor
func context(_ phone: Phone, _ g: Uuid, role: String = "member") -> GroupContext {
    GroupContext(core: phone.core, groupId: g, userId: phone.userId, role: role)
}
