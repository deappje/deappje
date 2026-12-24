import Foundation

/// One position from the phone's positioning, as the core's
/// `locationFix` takes it.
public struct PositionFix: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    /// How far off the position may be, in metres.
    public let accuracyM: Double
    /// When it was taken, milliseconds since the epoch.
    public let atMs: Int64

    public init(latitude: Double, longitude: Double, accuracyM: Double, atMs: Int64) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyM = accuracyM
        self.atMs = atMs
    }
}

/// What the person lets the app do with the phone's position.
public enum PositionAccess: Equatable, Sendable {
    /// Positions may be taken: while the app is in use, and in the
    /// background for a share started from it, with the system's blue
    /// indicator showing.
    case allowed
    /// The person said no to deappje, or took it back in Settings.
    case refused
    /// The phone takes no positions for any app: Location Services are
    /// off, or a restriction forbids them.
    case unavailable
}

/// What the positioning hands over once it runs.
public enum PositionEvent: Equatable, Sendable {
    /// A new position.
    case fix(PositionFix)
    /// The person took the permission back while it ran.
    case refused
}

/// The phone's positioning, as far as live location needs it: asking
/// for the permission, and the positions while a share runs, in the
/// background too. `CoreLocationPositions` on a phone, memory in a test.
/// It hands over every position as it comes: when one is written, at
/// most once a minute and after 50 metres, is the core's to decide
/// (`08-map.md`, L3 and L4), so nothing here filters by time or distance.
@MainActor
public protocol PositionSource: AnyObject {
    /// Asks the person for When In Use the first time, and answers what
    /// they allow.
    func requestAccess() async -> PositionAccess
    /// Starts handing over positions, one at a time and in order, until
    /// `stop`. Started again while it runs, the new handler takes over.
    func start(_ handle: @escaping @MainActor (PositionEvent) async -> Void)
    /// Stops the positions and the updates in the background.
    func stop()
    /// Whether positions are being taken.
    var isRunning: Bool { get }
}

/// Positioning in memory: a test's phone, moved by the test.
@MainActor
public final class MemoryPositionSource: PositionSource {
    /// What the person answers when asked.
    public var access: PositionAccess = .allowed
    /// How often the person was asked.
    public private(set) var asked = 0
    /// How often the positioning was started.
    public private(set) var starts = 0
    public private(set) var isRunning = false
    private var handle: (@MainActor (PositionEvent) async -> Void)?

    public init() {}

    public func requestAccess() async -> PositionAccess {
        asked += 1
        return access
    }

    public func start(_ handle: @escaping @MainActor (PositionEvent) async -> Void) {
        if !isRunning {
            starts += 1
        }
        isRunning = true
        self.handle = handle
    }

    public func stop() {
        isRunning = false
        handle = nil
    }

    /// The phone is somewhere: handed over, and awaited, while the
    /// positioning runs. Whether it was handed over.
    @discardableResult
    public func move(to fix: PositionFix) async -> Bool {
        guard isRunning, let handle else { return false }
        await handle(.fix(fix))
        return true
    }

    /// The person takes the permission back in Settings.
    public func revoke() async {
        access = .refused
        await handle?(.refused)
    }
}
