//
//  NotchNetworkRoute.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Network

/// Tells a notch module when this Mac loses its network and when it has one again, so a read that failed needn't wait out its
/// retry. It listens to macOS's own report of the default route and sends nothing. Requests go only through `NotchNetworkAccess`.
@MainActor
enum NotchNetworkRoute {
    /// Calls the handler with whether there is a network each time that changes. A network found at the start isn't told; having
    /// none is. The closure it returns stops the monitor.
    static func observe(handler: @escaping @MainActor (Bool) -> Void) -> () -> Void {
        observe(routes: NWPathMonitor().map { $0.status == .satisfied }, handler: handler)
    }

    /// The same over any report of whether there is a route.
    static func observe(
        routes: some AsyncSequence<Bool, Never> & Sendable,
        handler: @escaping @MainActor (Bool) -> Void
    ) -> () -> Void {
        let task = Task { @MainActor in
            var wasUp = true
            for await isUp in routes {
                guard !Task.isCancelled else { return }
                if isUp != wasUp { handler(isUp) }
                wasUp = isUp
            }
        }
        return { task.cancel() }
    }
}
