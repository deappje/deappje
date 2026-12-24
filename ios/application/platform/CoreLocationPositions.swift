import CoreLocation
import Foundation
import os

/// The phone's own positioning, `CLLocationManager` (`08-map.md`, L9):
/// When In Use is what is asked for, and updates in the background are
/// allowed only while a share runs, so the system's blue indicator says
/// so whenever deappje is not on the screen. The manager is made and its
/// delegate called on the main thread, which is where this object lives.
@MainActor
public final class CoreLocationPositions: NSObject, PositionSource, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var asking: [CheckedContinuation<PositionAccess, Never>] = []
    private var handle: (@MainActor (PositionEvent) async -> Void)?
    /// The positions on their way to the handler, one at a time: a
    /// handler awaits the core, and the next waits for it.
    private var queue: AsyncStream<PositionEvent>.Continuation?
    public private(set) var isRunning = false
    private let log = Logger(subsystem: "nl.deappje.app", category: "location")

    public override init() {
        super.init()
        manager.delegate = self
        // Fine enough to see 50 metres of movement; the core decides what
        // is written, so no distance filter here.
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
        // A share has an end the person chose: the system must not pause
        // it when the phone stands still, since a paused manager does not
        // resume in the background.
        manager.pausesLocationUpdatesAutomatically = false
    }

    public func requestAccess() async -> PositionAccess {
        if manager.authorizationStatus != .notDetermined {
            return await access(manager.authorizationStatus)
        }
        return await withCheckedContinuation { continuation in
            asking.append(continuation)
            manager.requestWhenInUseAuthorization()
        }
    }

    public func start(_ handle: @escaping @MainActor (PositionEvent) async -> Void) {
        self.handle = handle
        guard !isRunning else { return }
        isRunning = true
        let (events, queue) = AsyncStream<PositionEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.queue = queue
        Task { [weak self] in
            for await event in events {
                guard let handle = self?.handle else { continue }
                await handle(event)
            }
        }
        // Only now, and only until `stop`: Info.plist's `location`
        // background mode lets a share go on with the screen off.
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        handle = nil
        queue?.finish()
        queue = nil
    }

    /// What a status the person answered with lets the app do. A denial
    /// is the person's own, unless Location Services are off for every
    /// app, which the system reports the same way.
    private func access(_ status: CLAuthorizationStatus) async -> PositionAccess {
        switch status {
        case .authorizedWhenInUse, .authorizedAlways:
            return .allowed
        case .restricted:
            return .unavailable
        case .denied, .notDetermined:
            // Asked off the main thread: the system warns that the answer
            // can take a while.
            let enabled = await Task.detached { CLLocationManager.locationServicesEnabled() }.value
            return enabled ? .refused : .unavailable
        @unknown default:
            return .refused
        }
    }

    // MARK: CLLocationManagerDelegate, called on the main thread

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            guard status != .notDetermined else { return }
            let waiting = asking
            asking = []
            Task {
                let access = await self.access(status)
                for continuation in waiting {
                    continuation.resume(returning: access)
                }
                if access != .allowed, self.isRunning {
                    self.queue?.yield(.refused)
                }
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // A negative accuracy is the system saying the coordinate is no
        // position at all.
        let fixes = locations.filter { $0.horizontalAccuracy >= 0 }.map {
            PositionFix(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, accuracyM: $0.horizontalAccuracy, atMs: Int64(($0.timestamp.timeIntervalSince1970 * 1000).rounded()))
        }
        MainActor.assumeIsolated {
            for fix in fixes {
                queue?.yield(.fix(fix))
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        let text = error.localizedDescription
        MainActor.assumeIsolated {
            // No position for now is no reason to stop: the next one comes.
            log.info("no position: \(text, privacy: .public)")
            if denied, isRunning {
                queue?.yield(.refused)
            }
        }
    }
}
