//
//  LocationSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreLocation
import Foundation

/// Where this Mac is, for "Use my location". Made and asked only once the person picks that, after Rebrab's permission code
/// has been granted Location: creating it reads nothing and asks for nothing.
@MainActor
public protocol WeatherLocationSource: AnyObject {
    /// This Mac's position, rounded to 2 decimals, or nil when it can't be read.
    func currentCoordinate() async -> WeatherCoordinate?
}

/// Reads one position from CoreLocation. It never asks for authorization: that is Rebrab's permission code's, and this is
/// called only after it was granted.
@MainActor
final class CoreLocationSource: NSObject, WeatherLocationSource, @preconcurrency CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var continuation: CheckedContinuation<WeatherCoordinate?, Never>?
    private var timeout: Task<Void, Never>?

    func currentCoordinate() async -> WeatherCoordinate? {
        guard continuation == nil else { return nil }
        let manager = CLLocationManager()
        manager.delegate = self
        // A kilometre is all the weather needs, and the cheapest accuracy to ask for.
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        self.manager = manager
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.finish(nil)
            }
            manager.requestLocation()
        }
    }

    private func finish(_ coordinate: WeatherCoordinate?) {
        timeout?.cancel()
        timeout = nil
        manager?.delegate = nil
        manager = nil
        continuation?.resume(returning: coordinate)
        continuation = nil
    }

    func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let position = locations.last?.coordinate
        finish(position.flatMap { WeatherCoordinate(latitude: $0.latitude, longitude: $0.longitude) })
    }

    func locationManager(_: CLLocationManager, didFailWithError _: any Error) {
        finish(nil)
    }
}
