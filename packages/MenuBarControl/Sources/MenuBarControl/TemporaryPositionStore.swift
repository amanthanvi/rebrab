//
//  TemporaryPositionStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControlCore

/// The layout writer runs both operations under its ordinary grant and lane hold.
public enum PositionPresentation: Sendable {
    case open(TemporaryPosition)
    case close(TemporaryPosition, movedByUser: Bool = false)
}

extension PositionTableStore {
    /// Compare the table twice against the prepared move. A changed table on open
    /// falls back to the existing position. On close keep the marker through the
    /// write and read-back, so a crash at either side is safe to retry.
    public func present(
        _ presentation: PositionPresentation,
        authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil
    ) throws -> Outcome {
        try lock.withLock {
            try authorizeBeforeWrite?()
            switch presentation {
            case let .open(position):
                return try write(
                    plan: { fresh in
                        guard fresh.raw.compactMapValues(\.number) == position.before else {
                            throw WriteError.unauthorized("the position table changed")
                        }
                        return [position.move]
                    },
                    temporaryPosition: position,
                    authorizeBeforeWrite: authorizeBeforeWrite
                )
            case let .close(position, movedByUser):
                guard try journal.load().pendingPosition == position else {
                    throw WriteError.unauthorized("the temporary position was superseded")
                }
                let result = try write(
                    plan: { movedByUser ? [] : try position.restoration(in: $0) },
                    journaling: false,
                    originals: { _ in position.originalTable },
                    authorizeBeforeWrite: authorizeBeforeWrite
                )
                try authorizeBeforeWrite?()
                try journal.update { $0.finishTemporaryPosition(position) }
                return result
            }
        }
    }
}
