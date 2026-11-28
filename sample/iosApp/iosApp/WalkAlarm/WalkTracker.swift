//
//  WalkTracker.swift
//  iosApp
//
//  Measures the distance walked since the walk started, as a GPS track: the sum of the
//  distances between successive accepted fixes (the approach GPX trackers use, e.g.
//  merlos/iOS-Open-GPX-Tracker).
//
//  GPS fixes drift even when the phone is still, so a raw track counts distance while you
//  lie in bed. Before a fix is added to the track, the filters below throw out:
//  - fixes cached from before the walk started,
//  - imprecise fixes (worse than `maxAcceptedAccuracy`),
//  - moves smaller than the GPS uncertainty of either end (that's drift, not walking),
//  - jumps faster than a person can move (GPS glitches).
//

import CoreLocation
import Foundation

final class WalkTracker: NSObject, ObservableObject, CLLocationManagerDelegate {

    enum Status: Equatable {
        case idle
        case needsPermission
        case denied
        case reducedAccuracy
        case searching
        case walking
        case done
    }

    /// Fixes less precise than this are ignored.
    static let maxAcceptedAccuracy: CLLocationAccuracy = 50
    /// A move must be at least this long (and longer than the GPS uncertainty) to count.
    static let minimumStepMeters: CLLocationDistance = 5
    /// Faster than this between two fixes is treated as a GPS jump, not walking (m/s).
    static let maximumPlausibleSpeed: CLLocationSpeed = 7

    /// Upper bounds (meters) of GPS signal levels 6 (best) down to 1. Worse than the last is level 0.
    private static let signalLevelThresholds: [CLLocationAccuracy] = [6, 11, 31, 51, 101, 201]

    @Published private(set) var status: Status = .idle
    @Published private(set) var metersWalked: Double = 0
    @Published private(set) var currentAccuracy: CLLocationAccuracy?
    /// The accepted track, for drawing on the map.
    @Published private(set) var path: [CLLocationCoordinate2D] = []

    /// GPS signal strength, 0 (none) to 6 (excellent).
    var signalLevel: Int {
        guard let currentAccuracy else { return 0 }
        let index = Self.signalLevelThresholds.firstIndex { currentAccuracy < $0 }
        return index.map { Self.signalLevelThresholds.count - $0 } ?? 0
    }

    private let manager = CLLocationManager()
    private var requiredMeters: Double = 50
    private var anchor: CLLocation?
    private var startedAt = Date()
    private var isActive = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start(requiredMeters: Double) {
        self.requiredMeters = requiredMeters
        anchor = nil
        path = []
        metersWalked = 0
        currentAccuracy = nil
        startedAt = Date()
        isActive = true
        handleAuthorization()
    }

    func stop() {
        isActive = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isActive {
            handleAuthorization()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isActive else { return }

        for location in locations {
            add(location)
            if status == .done { return }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .denied {
            status = .denied
            stop()
        }
        // Other errors (e.g. .locationUnknown) are temporary; keep waiting for a fix.
    }

    // MARK: - Private

    private func add(_ location: CLLocation) {
        guard location.timestamp >= startedAt, location.horizontalAccuracy >= 0 else { return }

        currentAccuracy = location.horizontalAccuracy
        guard location.horizontalAccuracy <= Self.maxAcceptedAccuracy else { return }

        guard let anchor else {
            self.anchor = location
            path = [location.coordinate]
            status = .walking
            return
        }

        let step = location.distance(from: anchor)
        let uncertainty = max(Self.minimumStepMeters, location.horizontalAccuracy, anchor.horizontalAccuracy)

        if step < uncertainty {
            // Too small to tell apart from drift. If this fix is more precise, use it as the
            // new reference point, so later steps are measured from a better position.
            if location.horizontalAccuracy < anchor.horizontalAccuracy {
                self.anchor = location
                if !path.isEmpty { path[path.count - 1] = location.coordinate }
            }
            return
        }

        let seconds = location.timestamp.timeIntervalSince(anchor.timestamp)
        if seconds > 0, step / seconds > Self.maximumPlausibleSpeed {
            // GPS jump: start measuring again from here, without counting the jump.
            self.anchor = location
            path.append(location.coordinate)
            return
        }

        self.anchor = location
        path.append(location.coordinate)
        metersWalked += step

        if metersWalked >= requiredMeters {
            status = .done
            stop()
        }
    }

    private func handleAuthorization() {
        switch manager.authorizationStatus {
        case .notDetermined:
            status = .needsPermission
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            status = .denied
        case .authorizedWhenInUse, .authorizedAlways:
            if manager.accuracyAuthorization == .reducedAccuracy {
                status = .reducedAccuracy
                manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "WalkToDismiss")
            } else if anchor == nil {
                status = .searching
            }
            // Keep tracking when the screen locks mid-walk (requires the "location" background mode).
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            manager.startUpdatingLocation()
        @unknown default:
            status = .denied
        }
    }
}
