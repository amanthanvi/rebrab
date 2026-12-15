//
//  TriggerProfileOwner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A committed trigger request can own settings even when its layout did not fully apply.
/// A new manual selection always invalidates it, including a pick of the same profile.
public struct TriggerProfileOwner: Sendable, Equatable {
    public let request: UUID
    public let profile: UUID
    public let activeID: UUID?
    public let token: UUID

    public init?(
        previous: Self?,
        activeID: UUID?,
        token: UUID,
        origin: ActiveProfileOrigin
    ) {
        switch origin {
        case let .profileApply(requestID: raw?):
            guard let activeID, let request = UUID(uuidString: raw) else { return nil }
            self.request = request
            profile = activeID
        case let .clearedMixed(requestID: raw?, attemptedProfileID: attempted?):
            guard activeID == nil, let request = UUID(uuidString: raw) else { return nil }
            self.request = request
            profile = attempted
        case let .maintenance(attempted):
            guard let previous, previous.profile == attempted, activeID == nil || activeID == attempted else { return nil }
            request = previous.request
            profile = attempted
        default:
            return nil
        }
        self.activeID = activeID
        self.token = token
    }
}
