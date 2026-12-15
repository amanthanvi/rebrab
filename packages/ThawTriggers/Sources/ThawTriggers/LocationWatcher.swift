//
//  LocationWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreLocation
import Foundation
import TriggersCore

/// Location Services for the Wi-Fi name and for places. It is created on first use and asks for access
/// only when told to, which is when a trigger that needs it is saved.
@MainActor
final class LocationWatcher: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var isUpdating = false
    private var onLocation: (@MainActor (LocationReading) -> Void)?
    private var onAuthorization: (@MainActor (PermissionState) -> Void)?
    private var oneShot: CheckedContinuation<(latitude: Double, longitude: Double)?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        // Every update is passed on. A distance filter would hold back a better fix of the same spot that
        // follows a coarse first one, and the place can't be recognised without it.
        manager.distanceFilter = kCLDistanceFilterNone
    }

    var permission: PermissionState {
        switch manager.authorizationStatus {
        case .notDetermined: .notDetermined
        case .restricted: .unavailable
        case .denied: .denied
        default: .granted
        }
    }

    func observeAuthorization(_ onAuthorization: @escaping @MainActor (PermissionState) -> Void) {
        self.onAuthorization = onAuthorization
    }

    func requestAccess() {
        guard manager.authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// Follows the Mac while a trigger watches a place and Location is allowed.
    func startUpdating(_ onLocation: @escaping @MainActor (LocationReading) -> Void) {
        self.onLocation = onLocation
        guard permission.isGranted, !isUpdating else { return }
        isUpdating = true
        manager.startUpdatingLocation()
    }

    func stopUpdating() {
        onLocation = nil
        guard isUpdating else { return }
        isUpdating = false
        manager.stopUpdatingLocation()
    }

    /// One fix for the editor to fill in a place. Nil without access or a fix.
    func currentFix() async -> (latitude: Double, longitude: Double)? {
        guard permission.isGranted, oneShot == nil else { return nil }
        return await withCheckedContinuation { continuation in
            oneShot = continuation
            manager.requestLocation()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.finishOneShot(nil)
            }
        }
    }

    private func finishOneShot(_ value: (latitude: Double, longitude: Double)?) {
        oneShot?.resume(returning: value)
        oneShot = nil
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_: CLLocationManager) {
        onAuthorization?(permission)
        if !permission.isGranted {
            // Access taken away: stop, and say there is no fix, so one from before is never taken for current.
            if isUpdating {
                isUpdating = false
                manager.stopUpdatingLocation()
            }
            onLocation?(.unknown)
        } else if onLocation != nil, !isUpdating {
            isUpdating = true
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        finishOneShot((location.coordinate.latitude, location.coordinate.longitude))
        onLocation?(.fix(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: max(0, location.horizontalAccuracy)
        ))
    }

    func locationManager(_: CLLocationManager, didFailWithError _: any Error) {
        finishOneShot(nil)
    }
}
