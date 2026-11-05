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
        }
    }

    /// Whether the error is the network being away, which the offline
    /// indicator says and no banner needs to.
    public static func isOutage(_ error: Error) -> Bool {
        if case let .Api(code, _)? = error as? CoreError { return code == "unavailable" }
        return false
    }

    private static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        let capitalised = first.uppercased() + text.dropFirst()
        return capitalised.hasSuffix(".") ? capitalised : capitalised + "."
    }
}
