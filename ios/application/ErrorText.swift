import DeappjeCore
import Foundation

/// An error as a screen says it. The core's own sentences (why a value is
/// refused, why a write is forbidden) are shown as they come.
public enum ErrorText {
    /// One line for the person.
    public static func describe(_ error: Error) -> String {
        guard let error = error as? CoreError else { return error.localizedDescription }
        switch error {
        case let .Api(code, detail):
            if code == "unavailable" { return "No connection to the server." }
            return detail.isEmpty ? "The server refused (\(code))." : sentence(detail)
        case .NotSignedIn:
            return "You are signed out."
        case .NoKey:
            return "This device has no key of this group yet."
        case let .Invalid(reason):
            return sentence(reason)
        case .Unknown:
            return "That is no longer here."
        case let .Forbidden(reason):
            return sentence(reason)
        case let .Login(detail):
            return "Signing in failed: \(detail)"
        case .Link:
            return "That is not an invite link."
        case let .Crypto(detail):
            return sentence(detail)
        case .Pin:
            return "A known device offers another key. Compare its code before going on."
        case .NewerObject:
            return "This was changed in a newer version of deappje. Update the app to edit it."
        }
    }

    /// What the sign-in screen says when the sign-in service cannot be
    /// reached (`Api` with `unavailable` from the sign-in calls): nobody
    /// answered, so nothing about the sign-in itself failed.
    public static let signInUnreachable = "The sign-in service cannot be reached. Check that this phone is online, then try again."

    /// One part of a sync that did not go, in words, for the group it was
    /// in (nil when it was for no group). Nil for an unreachable server:
    /// that is the offline state, which the footer says, not an error.
    public static func describe(_ kind: SyncFailureKind, in group: String?) -> String? {
        let place = group.map { " in \($0)" } ?? ""
        switch kind {
        case .unreachable:
            return nil
        case .serverFailed:
            return "The server ran into a problem\(place)."
        case let .refused(code, detail):
            switch code {
            case "permission_denied":
                return group.map { "The server did not let this phone into \($0): you may no longer be a member." } ?? "The server did not let this phone in: you may have been signed out."
            case "not_found":
                return "The server no longer has something\(place) this phone asked for."
            default:
                let reason = detail.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                return reason.isEmpty ? "The server refused something\(place)." : "The server refused something\(place): \(reason)."
            }
        case .noKey:
            return group.map { "This phone has no key of \($0) yet. A member approves it, and it reads the group from then on." } ?? "This phone has no key of a group yet. A member approves it, and it reads the group from then on."
        case let .other(detail):
            let reason = detail.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return reason.isEmpty ? "Something went wrong on this phone\(place)." : "Something went wrong on this phone\(place): \(reason)."
        }
    }

    /// Whether the error is the network being away, which the offline
    /// indicator says and no banner needs to.
    public static func isOutage(_ error: Error) -> Bool {
        if case let .Api(code, _)? = error as? CoreError { return code == "unavailable" }
        return false
    }

    /// Whether a download failed because the file is not there: the bucket
    /// keeps a file for 28 days, and anything else is another failure.
    public static func isGone(_ error: Error) -> Bool {
        if case let .Api(code, _)? = error as? CoreError { return code == "not_found" }
        return false
    }

    /// Why a scanned or pasted device code approved nothing, in words.
    public static func describe(_ error: PairingError) -> String {
        switch error {
        case .NotACode:
            return "That is not a deappje device code."
        case .NoRequest:
            return "That device has asked for nothing this phone can give. Open deappje on it, let it sync once, and scan again."
        case let .Mismatch(_, shown, offered):
            return "Nothing was approved: the server offers another key for that device (\(offered)) than the one its screen shows (\(shown)). Do not approve it by hand either."
        case let .Failed(kind, code, detail):
            if kind == "api", code == "unavailable" { return "No connection to the server." }
            if kind == "not_signed_in" { return "You are signed out." }
            return detail.isEmpty ? "Approving that device failed." : "Approving that device failed: \(detail)"
        }
    }

    /// Why a tap on Approve approved nothing, in words.
    public static func describe(_ error: ApprovalError) -> String {
        switch error {
        case .Gone:
            return "That request is no longer waiting: another device answered it, or its device is gone."
        case let .Changed(_, shown, offered):
            return "Nothing was approved: the server now offers another device or key under that request (\(offered)) than this screen showed (\(shown)). Do not approve a device whose code keeps changing."
        case .NeedsPairing:
            return "Nothing is shared with that device that its keys could be sealed under. Scan its QR, paste its code, or send it an invite link."
        case let .Failed(kind, code, detail):
            if kind == "api", code == "unavailable" { return "No connection to the server." }
            if kind == "not_signed_in" { return "You are signed out." }
            return detail.isEmpty ? "Approving that device failed." : "Approving that device failed: \(detail)"
        }
    }

    private static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        let capitalised = first.uppercased() + text.dropFirst()
        return capitalised.hasSuffix(".") ? capitalised : capitalised + "."
    }
}
