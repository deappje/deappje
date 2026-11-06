import DeappjeCore
import Foundation
import Observation

/// Where this device keeps what its person chose: small strings by key.
public protocol PreferenceStore: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String?, forKey key: String)
}

/// The app's own defaults.
public final class DefaultsPreferenceStore: PreferenceStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    public func set(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Preferences kept in memory: a test's device.
public final class MemoryPreferenceStore: PreferenceStore {
    private var values: [String: String] = [:]

    public init() {}

    public func string(forKey key: String) -> String? {
        values[key]
    }

    public func set(_ value: String?, forKey key: String) {
        values[key] = value
    }
}

/// What a person set on this device, never synced: the upload quality,
/// for the device and, where they chose one, for a group
/// (docs/01-deappje/07-shells.md: "This device", "Group settings"), and
/// which groups' calendars are mirrored into the phone's own.
@MainActor
@Observable
public final class Preferences {
    private let store: PreferenceStore
    private static let qualityKey = "upload-quality"
    /// Counts the changes, so a screen that shows a preference draws again.
    private var changes = 0

    public init(store: PreferenceStore = MemoryPreferenceStore()) {
        self.store = store
    }

    /// This device's upload quality.
    public var uploadQuality: UploadQuality {
        get {
            _ = changes
            return store.string(forKey: Preferences.qualityKey).flatMap(UploadQuality.init(rawValue:)) ?? .fallback
        }
        set {
            store.set(newValue.rawValue, forKey: Preferences.qualityKey)
            changes += 1
        }
    }

    /// The quality chosen for one group on this device, if one was.
    public func groupUploadQuality(_ groupId: Uuid) -> UploadQuality? {
        _ = changes
        return store.string(forKey: "\(Preferences.qualityKey).\(groupId)").flatMap(UploadQuality.init(rawValue:))
    }

    /// Chooses a quality for one group; nil goes back to the device's.
    public func setGroupUploadQuality(_ quality: UploadQuality?, for groupId: Uuid) {
        store.set(quality?.rawValue, forKey: "\(Preferences.qualityKey).\(groupId)")
        changes += 1
    }

    /// Whether a group's calendar is mirrored into this phone's own.
    public func mirrorsCalendar(_ groupId: Uuid) -> Bool {
        _ = changes
        return store.string(forKey: "calendar-mirror.\(groupId)") == "on"
    }

    /// Turns a group's calendar mirror on or off.
    public func setMirrorsCalendar(_ on: Bool, for groupId: Uuid) {
        store.set(on ? "on" : nil, forKey: "calendar-mirror.\(groupId)")
        changes += 1
    }

    /// The groups a sync reported gone on the server which this device
    /// still holds, and whether each was deleted for everyone (true) or
    /// this member was removed from it (false): told once by the core,
    /// kept here until the person forgets the group.
    public var goneGroups: [(groupId: Uuid, deleted: Bool)] {
        get {
            _ = changes
            return (store.string(forKey: "gone-groups") ?? "").split(separator: ",").compactMap { entry in
                let parts = entry.split(separator: ":")
                return parts.count == 2 ? (String(parts[0]), parts[1] == "deleted") : nil
            }
        }
        set {
            let text = newValue.map { "\($0.groupId):\($0.deleted ? "deleted" : "removed")" }.joined(separator: ",")
            store.set(text.isEmpty ? nil : text, forKey: "gone-groups")
            changes += 1
        }
    }

    /// What a photo picked for the group is resized to.
    public func uploadQuality(for groupId: Uuid) -> UploadQuality {
        groupUploadQuality(groupId) ?? uploadQuality
    }
}
