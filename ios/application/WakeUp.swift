import DeappjeCore
import Foundation
import os

/// A silent push is a hurry-up, never a message (core/AGENTS.md,
/// "Wake-ups"): its `reason` names a `Core` call the app makes anyway on
/// the foreground and on its timer. The payload is `{"aps": {...}, "wake":
/// {"reason": ..., ids...}}` (nanoservices/device/src/push.rs).
public enum WakeUp: Equatable, Sendable {
    /// `head`, `keys`, `rotate`, `history`: sync.
    case sync
    /// `key_request`: the approver's list, and the approval shown.
    case keyRequest
    /// `history_ready`: hand it to the core, then sync.
    case historyReady(requestId: Uuid, throughSeq: Int64, complete: Bool)

    /// What a push turned out to be.
    public enum Reading: Equatable, Sendable {
        /// A wake-up this app knows.
        case wake(WakeUp)
        /// No wake-up of this app's: another kind of push, or a reason a
        /// newer server sends. Nothing to do.
        case unknown
        /// A wake-up whose payload does not hold what its reason needs.
        /// Nothing to do, and worth a line in the log.
        case malformed(String)
    }

    /// Reads the push's `userInfo`.
    public static func read(userInfo: [AnyHashable: Any]) -> Reading {
        guard let entry = userInfo["wake"] else { return .unknown }
        guard let wake = entry as? [AnyHashable: Any] else { return .malformed("wake is not a map") }
        var payload: [String: String] = [:]
        for (key, value) in wake {
            guard let key = key as? String else { continue }
            payload[key] = value as? String ?? String(describing: value)
        }
        return read(payload: payload)
    }

    /// Reads the flattened string map the server sends.
    public static func read(payload: [String: String]) -> Reading {
        guard let reason = payload["reason"] else { return .malformed("no reason") }
        switch reason {
        case "head", "keys", "rotate", "history":
            return .wake(.sync)
        case "key_request":
            return .wake(.keyRequest)
        case "history_ready":
            guard let requestId = payload["request_id"], !requestId.isEmpty else { return .malformed("history_ready without request_id") }
            guard let throughSeq = payload["through_seq"].flatMap({ Int64($0) }) else { return .malformed("history_ready without through_seq") }
            guard let complete = payload["complete"].flatMap({ Bool($0) }) else { return .malformed("history_ready without complete") }
            return .wake(.historyReady(requestId: requestId, throughSeq: throughSeq, complete: complete))
        default:
            return .unknown
        }
    }

    /// From the push's `userInfo`; nil when it is no wake-up this app knows.
    public init?(userInfo: [AnyHashable: Any]) {
        guard case let .wake(wake) = WakeUp.read(userInfo: userInfo) else { return nil }
        self = wake
    }

    /// From the flattened string map the server sends.
    public init?(payload: [String: String]) {
        guard case let .wake(wake) = WakeUp.read(payload: payload) else { return nil }
        self = wake
    }
}

/// What a wake-up reaches: the app's model, which makes the same calls on
/// the foreground and on its timer.
@MainActor
public protocol WakeUpTarget: AnyObject {
    /// One sync of everything.
    func sync() async
    /// The approver's list, read again.
    func refreshPending() async
    /// A holder answered this device's history request.
    func historyReady(requestId: Uuid, throughSeq: Int64, complete: Bool) async
}

/// The push dispatcher: a reason to the call it names, nothing else. A
/// dropped or unreadable push loses nothing, since the next foreground and
/// the timer make the same calls.
@MainActor
public struct WakeUpDispatcher {
    /// What a push led to.
    public enum Outcome: Equatable, Sendable {
        /// The calls its reason names were made.
        case handled(WakeUp)
        /// Not a wake-up of this app's, or a reason it does not know.
        case ignored
        /// A payload its reason cannot use: ignored and logged.
        case malformed
    }

    private let target: WakeUpTarget
    private let log: (String) -> Void

    /// `log` gets one line per malformed payload; the system log by default.
    public init(target: WakeUpTarget, log: ((String) -> Void)? = nil) {
        self.target = target
        let logger = Logger(subsystem: "nl.deappje.app", category: "push")
        self.log = log ?? { line in logger.error("\(line, privacy: .public)") }
    }

    /// A push as the app delegate received it.
    public func dispatch(userInfo: [AnyHashable: Any]) async -> Outcome {
        await dispatch(WakeUp.read(userInfo: userInfo))
    }

    /// A push's string map.
    public func dispatch(payload: [String: String]) async -> Outcome {
        await dispatch(WakeUp.read(payload: payload))
    }

    private func dispatch(_ reading: WakeUp.Reading) async -> Outcome {
        switch reading {
        case let .wake(wake):
            await dispatch(wake)
            return .handled(wake)
        case .unknown:
            return .ignored
        case let .malformed(why):
            log("a wake-up that cannot be read: \(why)")
            return .malformed
        }
    }

    /// The call a wake-up names.
    public func dispatch(_ wake: WakeUp) async {
        switch wake {
        case .sync:
            await target.sync()
        case .keyRequest:
            await target.refreshPending()
        case let .historyReady(requestId, throughSeq, complete):
            await target.historyReady(requestId: requestId, throughSeq: throughSeq, complete: complete)
            await target.sync()
        }
    }
}
