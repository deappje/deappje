import DeappjeCore
import Foundation
import Observation

/// One group's chat: its messages, oldest first.
@MainActor
@Observable
public final class ChatModel: SectionModel {
    /// The messages this device can read, oldest first.
    public var messages: [ObjectView] {
        snapshot.all(.message).sorted(by: GroupSnapshot.oldestFirst)
    }
}
