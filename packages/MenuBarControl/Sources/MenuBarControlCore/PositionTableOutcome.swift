//
//  PositionTableOutcome.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// A preference writer was called before an error, so its changes may have reached the table.
public struct WriteErrorEvidence: Error, Sendable, CustomStringConvertible {
    public let underlying: any Error
    public let planned: [PositionChange]
    public let possiblyTouched: [PositionChange]

    public init(underlying: any Error, planned: [PositionChange], possiblyTouched: [PositionChange]) {
        self.underlying = underlying
        self.planned = planned
        self.possiblyTouched = possiblyTouched
    }

    public var description: String { String(describing: underlying) }
}
