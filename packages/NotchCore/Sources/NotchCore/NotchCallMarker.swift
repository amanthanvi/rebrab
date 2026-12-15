//
//  NotchCallMarker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A safe-mode marker around one risky call, such as the HUDs module's first private brightness
/// write (S10 plan §10). It's the module's own, apart from its startup marker:
/// - it's stamped with this launch and stored before the call, so a crash inside the call leaves it;
/// - only the call's return clears it: the 30 s startup clear, the first show, a module stop and a
///   clean quit all leave it while the call is in flight;
/// - one found at the next launch strikes the module, as a surviving startup marker does.
///
/// It may be used from any thread, as from a writer queue off the main actor.
public struct NotchCallMarker: Sendable {
    private let begin: @Sendable () -> Void
    private let finish: @Sendable () -> Void

    public init(begin: @escaping @Sendable () -> Void, end: @escaping @Sendable () -> Void) {
        self.begin = begin
        self.finish = end
    }

    /// A marker that marks nothing, for a context with no safe mode behind it.
    public static let none = NotchCallMarker(begin: { /* No safe mode. */ }, end: { /* No safe mode. */ })

    /// Runs `body` inside the marker: stored before it starts, cleared when it returns or throws.
    public func around<T>(_ body: () throws -> T) rethrows -> T {
        begin()
        defer { finish() }
        return try body()
    }

    /// Stores the marker, for a span that isn't one synchronous call. Pair it with `end()`.
    public func start() {
        begin()
    }

    /// Clears the marker `start()` stored.
    public func end() {
        finish()
    }
}
