import DeappjeCore
import Foundation
import Observation

/// A group's settings: its profile, which every member holds and any
/// member who writes may change, and what this device does for the group
/// (the upload quality), which stays on this device.
@MainActor
@Observable
public final class GroupSettingsModel: SectionModel {
    /// The group's profile.
    public override var kinds: [ObjectKind] {
        [.groupProfile]
    }

    /// The choices for how long messages are kept, in months: nil is the
    /// group's default of twelve, 0 keeps them for good.
    public static let retentionChoices: [UInt32?] = [nil, 1, 3, 6, 24, 0]

    /// What a retention choice is called.
    public static func title(ofRetention months: UInt32?) -> String {
        switch months {
        case nil: "12 months"
        case 0?: "For good"
        case 1?: "1 month"
        case let months?: "\(months) months"
        }
    }

    /// The group's profile, while this device can read it.
    public var profile: GroupProfile? {
        snapshot[core.groupProfileId(groupId: groupId)]?.body.groupProfile
    }

    /// Changes the group's profile. Only the fields that changed travel:
    /// two members changing different ones both keep theirs.
    public func save(name: String, description: String, kind: GroupKind, retentionMonths: UInt32?, avatar: Data?) async throws {
        let id = core.groupProfileId(groupId: groupId)
        let body = GroupProfile(name: name, description: description, avatar: avatar ?? Data(), messageRetentionMonths: retentionMonths, kind: kind)
        let exists = snapshot[id] != nil
        try await write {
            if exists {
                try await core.editObject(groupId: groupId, id: id, body: .groupProfile(body))
            } else {
                _ = try await core.createObject(groupId: groupId, parentId: nil, body: .groupProfile(body))
            }
        }
    }

    /// The upload quality chosen for this group on this device; nil is
    /// the device's own.
    public var uploadQuality: UploadQuality? {
        get { context.preferences.groupUploadQuality(groupId) }
        set { context.preferences.setGroupUploadQuality(newValue, for: groupId) }
    }
}
