import DeappjeCore
import DeappjeShell
import Foundation
import Observation
import os

/// Live location from this phone (`08-map.md`, "Live location"): the
/// person shares their position in a group for a set time, the phone's
/// positioning runs while any share does, in the background too, and
/// every position goes to the core, which decides what is written and
/// when a share is over. Nothing here keeps its own idea of a share: what
/// runs and until when is the core's `sharing()`, read again after every
/// change, every sync and at a share's end.
@MainActor
@Observable
public final class PositionSharing {
    /// How long a person shares for (L2): there is no sharing without an end.
    public enum Length: CaseIterable, Identifiable, Sendable {
        case quarterHour, hour, eightHours

        public var id: Self { self }

        public var ms: Int64 {
            switch self {
            case .quarterHour: 15 * 60 * 1000
            case .hour: 60 * 60 * 1000
            case .eightHours: 8 * 60 * 60 * 1000
            }
        }

        /// What the choice says.
        public var title: String {
            switch self {
            case .quarterHour: "For 15 minutes"
            case .hour: "For an hour"
            case .eightHours: "For 8 hours"
            }
        }
    }

    /// The groups this phone shares its position in, and until when, as
    /// the core last said.
    public private(set) var shares: [LocationSharing] = []
    /// Why the position is not shared where the person asked for it: a
    /// permission refused or taken back. Nil once dismissed, or once a
    /// share began.
    public var problem: String?
    /// The positions handed to the core, for the screens that say so and
    /// the tests.
    public private(set) var fixesHandled = 0

    private let core: Core
    private let source: PositionSource
    private let clock: Clock
    /// The app's sync, which sends a written position and takes an ended
    /// share's position down for everyone. Set by the app's model.
    var sync: (@MainActor () async -> Void)?
    /// Waits for the nearest end, to stop there.
    private var ending: Task<Void, Never>?
    private let log = Logger(subsystem: "nl.deappje.app", category: "location")

    /// `clock` is the core's: what "now" is when a share's end is set and
    /// waited for.
    public init(core: Core, source: PositionSource, clock: Clock = SystemClock()) {
        self.core = core
        self.source = source
        self.clock = clock
    }

    /// Now, on the clock the core reads.
    public var nowMs: Int64 {
        clock.nowMs()
    }

    /// Whether the positioning runs.
    public var isRunning: Bool {
        source.isRunning
    }

    /// Whether this phone shares its position in the group.
    public func isSharing(in groupId: Uuid) -> Bool {
        shares.contains { $0.groupId == groupId }
    }

    /// Shares this phone's position in a group for one of the lengths, or
    /// gives a share that runs a new end: the permission first (When In
    /// Use), then the core, then the positioning. Refused, nothing is
    /// shared and `problem` says why. Whether it is shared.
    @discardableResult
    public func share(in groupId: Uuid, for length: Length) async -> Bool {
        problem = nil
        let access = await source.requestAccess()
        guard access == .allowed else {
            problem = PositionSharing.text(for: access)
            await refresh()
            return false
        }
        do {
            try await core.shareLocation(groupId: groupId, untilMs: clock.nowMs() + length.ms)
        } catch {
            problem = ErrorText.describe(error)
            await refresh()
            return false
        }
        await refresh()
        // A share given a new end writes the position again with it (the
        // core does, a still phone would never say it): the sync sends it.
        await sync?()
        return true
    }

    /// Stops sharing in a group: the position is taken down for everyone
    /// by the sync that follows at once.
    public func stop(in groupId: Uuid) async {
        do {
            try await core.stopSharing(groupId: groupId)
        } catch {
            problem = ErrorText.describe(error)
        }
        await refresh()
        await sync?()
    }

    /// Stops every share, with no sync: before a sign-out, whose own sync
    /// sends the deletes.
    public func stopAll() async {
        for share in await core.sharing() {
            try? await core.stopSharing(groupId: share.groupId)
        }
        await refresh()
    }

    /// Reads what the core says this phone shares and has the positioning
    /// follow: running while any share runs, stopped when none does, and
    /// a wait for the nearest end.
    public func refresh() async {
        shares = await core.sharing()
        ending?.cancel()
        ending = nil
        guard let next = shares.map(\.untilMs).min() else {
            source.stop()
            return
        }
        if !source.isRunning {
            source.start { [weak self] event in await self?.handle(event) }
        }
        let wait = max(0, next - clock.nowMs())
        ending = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return }
            await self?.reachedEnd()
        }
    }

    /// A share's end came: the sync takes its position down (the core
    /// ends the share there), and the positioning stops with the last one.
    private func reachedEnd() async {
        ending = nil
        await sync?()
        await refresh()
    }

    private func handle(_ event: PositionEvent) async {
        switch event {
        case let .fix(fix):
            await received(fix)
        case .refused:
            // The person took the permission back: nothing more can be
            // shared, so every share stops and the notice says why.
            for share in shares {
                try? await core.stopSharing(groupId: share.groupId)
            }
            problem = "Sharing your location stopped: deappje may no longer use it. You can allow it again in Settings, under deappje, Location."
            await refresh()
            await sync?()
        }
    }

    /// A position, to the core. What it wrote goes with a sync; a share
    /// it ended goes from the notice, and its position with the sync.
    private func received(_ fix: PositionFix) async {
        do {
            let report = try await core.locationFix(lat: fix.latitude, lng: fix.longitude, accuracyM: fix.accuracyM, atMs: fix.atMs)
            fixesHandled += 1
            if !report.ended.isEmpty {
                await refresh()
            }
            if !report.written.isEmpty || !report.ended.isEmpty {
                await sync?()
            }
        } catch {
            log.error("a position was not taken: \(String(describing: error), privacy: .public)")
        }
    }

    /// Why nothing is shared, in words.
    static func text(for access: PositionAccess) -> String? {
        switch access {
        case .allowed:
            nil
        case .refused:
            "Your location is not shared: deappje may not use it. You can allow it in Settings, under deappje, Location."
        case .unavailable:
            "Your location is not shared: Location Services are off on this phone. You can turn them on in Settings, under Privacy and Security."
        }
    }

    // MARK: Words

    /// When a share ends, as the notice and the members screen say it: the
    /// time today, the time and "tomorrow" past midnight, the date further.
    public static func endText(_ untilMs: Int64, now nowMs: Int64, calendar: Calendar = .current) -> String {
        let until = Date(timeIntervalSince1970: Double(untilMs) / 1000)
        let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let time = until.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(until, inSameDayAs: now) {
            return time
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(until, inSameDayAs: tomorrow) {
            return "\(time) tomorrow"
        }
        return until.formatted(date: .abbreviated, time: .shortened)
    }

    /// How long ago a position was taken, in words.
    public static func ageText(_ ageMs: Int64) -> String {
        let minutes = max(0, ageMs) / 60_000
        if minutes < 1 {
            return "just now"
        }
        if minutes < 60 {
            return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        }
        let hours = minutes / 60
        let rest = minutes % 60
        let hourText = hours == 1 ? "1 hour" : "\(hours) hours"
        if rest == 0 {
            return "\(hourText) ago"
        }
        return rest == 1 ? "\(hourText) and 1 minute ago" : "\(hourText) and \(rest) minutes ago"
    }
}
