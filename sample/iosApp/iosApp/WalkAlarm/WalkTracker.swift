//
//  WalkTracker.swift
//  iosApp
//
//  Measures how far the phone has moved (straight line, GPS) since the walk started.
//  Straight-line distance means pacing beside the bed doesn't count.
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

    /// GPS fixes less precise than this are ignored, so that GPS drift isn't counted as walking.
    static let maxAcceptedAccuracy: CLLocationAccuracy = 40

    @Published private(set) var status: Status = .idle
    @Published private(set) var metersWalked: Double = 0
    @Published private(set) var currentAccuracy: CLLocationAccuracy?

    private let manager = CLLocationManager()
    private var requiredMeters: Double = 50
    private var origin: CLLocation?
    private var startedAt = Date()
    private var isActive = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start(requiredMeters: Double) {
        self.requiredMeters = requiredMeters
        origin = nil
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
            // Ignore cached fixes from before the walk started.
            guard location.timestamp >= startedAt else { continue }
            guard location.horizontalAccuracy >= 0 else { continue }

            currentAccuracy = location.horizontalAccuracy
            guard location.horizontalAccuracy <= Self.maxAcceptedAccuracy else { continue }

            guard let origin else {
                self.origin = location
                status = .walking
                continue
            }

            metersWalked = max(metersWalked, location.distance(from: origin))

            if metersWalked >= requiredMeters {
                status = .done
                stop()
                return
            }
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
            } else if origin == nil {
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
