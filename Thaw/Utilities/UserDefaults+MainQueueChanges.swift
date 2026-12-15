//
//  UserDefaults+MainQueueChanges.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation

nonisolated extension UserDefaults {
    /// `didChangeNotification` from every defaults object, delivered on the main queue.
    ///
    /// UserDefaults posts the notification on the thread that wrote. A main-actor subscriber that took it there ran off
    /// the main thread, and Swift's isolation check stopped the process: in CI, every test that wrote a scratch suite
    /// from the cooperative pool brought down the test host once the app's setup had run. Subscribe through this, and
    /// put no closure before it.
    static var changesOnMainQueue: AnyPublisher<Notification, Never> {
        NotificationCenter.default.publisher(for: didChangeNotification)
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
