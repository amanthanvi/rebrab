//
//  TriggerSources.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the running sources have to watch, from the enabled triggers.
public struct SourceNeeds: Equatable, Sendable {
    public var kinds: Set<TriggerSourceKind> = []
    public var scripts: [ScriptCondition] = []
    /// The next moment the clock alone changes an answer, so a source can wake the Mac then.
    public var nextClockChange: Date?

    public init(kinds: Set<TriggerSourceKind> = [], scripts: [ScriptCondition] = [], nextClockChange: Date? = nil) {
        self.kinds = kinds
        self.scripts = scripts
        self.nextClockChange = nextClockChange
    }
}

/// The part of the system that tells the engine what is true. A source watches by notification
/// and observer, not by looking over and over, and runs only while an enabled trigger needs it.
@MainActor
public protocol TriggerSources: AnyObject {
    /// How a source reports: it edits the environment, and the engine looks again.
    var report: (@MainActor (_ change: (inout TriggerEnvironment) -> Void) -> Void)? { get set }

    /// Starts the sources needed and stops the rest.
    func configure(_ needs: SourceNeeds)

    /// Asks macOS for a permission. Called only when the user saves a trigger that needs it.
    func requestPermission(_ permission: TriggerPermission)

    /// Reads the permissions' current state into the environment.
    func refreshPermissions()

    /// A fix of where the Mac is now, once Location is allowed, to fill in a place.
    func currentPlace() async -> (latitude: Double, longitude: Double)?
}
