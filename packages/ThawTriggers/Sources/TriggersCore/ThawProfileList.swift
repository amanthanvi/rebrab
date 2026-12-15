//
//  ThawProfileList.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// A profile as rebrab://list-profiles describes it.
public struct ThawProfile: Decodable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let isActive: Bool

    public init(id: UUID, name: String, isActive: Bool) {
        self.id = id
        self.name = name
        self.isActive = isActive
    }
}

/// Reads Rebrab's answers to rebrab://list-profiles and rebrab://apply-profile.
public enum ThawProfileReplies {
    public struct Listing: Equatable, Sendable {
        public let requestID: String?
        public let profiles: Result<[ThawProfile], ThawItemList.Failure>
        public let activeProfileID: UUID?
    }

    public struct Applied: Equatable, Sendable {
        public let requestID: String?
        public let profileID: UUID?
        public let episodeGeneration: UUID?
        public let outcome: ApplyOutcome
        public let settingsApplied: Bool
        public var retryPending = false
        /// Nil on success, otherwise the explanation Rebrab supplied.
        public let problem: String?
    }

    public enum ApplyOutcome: Equatable, Sendable {
        case applied
        case unverified
        case superseded
        case refused
    }

    private struct Payload: Decodable {
        let profiles: [ThawProfile]?
        let activeProfileId: String?
        let profileId: String?
        let profileEpisode: String?
        let outcome: String?
        let settingsApplied: Bool?
        let retryPending: Bool?
    }

    private struct Envelope: Decodable {
        let operation: String
        let requestId: String?
        let status: String
        let error: String?
        let details: String?
        let data: Payload?
    }

    private static func envelope(_ url: URL, operation: String) -> Envelope? {
        guard url.host == operation,
              let json = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                  .queryItems?.first(where: { $0.name == "data" })?.value,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(json.utf8)),
              envelope.operation == operation
        else { return nil }
        return envelope
    }

    public static func listing(fromCallback url: URL) -> Listing? {
        guard let envelope = envelope(url, operation: "list-profiles") else { return nil }
        if envelope.status == "success", let profiles = envelope.data?.profiles {
            return Listing(
                requestID: envelope.requestId,
                profiles: .success(profiles),
                activeProfileID: envelope.data?.activeProfileId.flatMap(UUID.init(uuidString:))
            )
        }
        return Listing(
            requestID: envelope.requestId,
            profiles: .failure(.thaw(code: envelope.error ?? "unknown", details: envelope.details ?? "")),
            activeProfileID: nil
        )
    }

    public static func applied(fromCallback url: URL) -> Applied? {
        guard let envelope = envelope(url, operation: "apply-profile") else { return nil }
        // Older builds reported that settings ran but the layout was unavailable as success.
        let legacySettingsOnly = envelope.data?.outcome == "appliedWithoutLayout"
        let outcome: ApplyOutcome = switch envelope.status {
        case "success" where !legacySettingsOnly: .applied
        case "unverified": .unverified
        case _ where envelope.data?.outcome == "superseded": .superseded
        default: .refused
        }
        return Applied(
            requestID: envelope.requestId,
            profileID: envelope.data?.profileId.flatMap(UUID.init(uuidString:)),
            episodeGeneration: envelope.data?.profileEpisode.flatMap(UUID.init(uuidString:)),
            outcome: outcome,
            settingsApplied: envelope.data?.settingsApplied ?? (legacySettingsOnly || outcome == .applied),
            retryPending: envelope.data?.retryPending == true,
            problem: outcome == .applied ? nil : (envelope.details ?? envelope.error ?? envelope.data?.outcome ?? "unknown")
        )
    }
}

/// The profiles Rebrab last reported, asked for with rebrab://list-profiles.
@MainActor
@Observable
public final class ThawProfileSource {
    public private(set) var profiles: [ThawProfile] = []
    public private(set) var activeProfileID: UUID?
    public private(set) var problem: String?
    @ObservationIgnored public var request: ((String) -> Void)?
    /// Called with the active profile after each reply that names one.
    @ObservationIgnored public var onActiveProfile: ((UUID) -> Void)?
    /// Called after every answer to the request in flight, whether or not it names an active profile.
    @ObservationIgnored public var onAnswer: (() -> Void)?
    @ObservationIgnored private var pendingRequestID: String?

    public init() {}

    public func refresh() {
        let requestID = UUID().uuidString
        pendingRequestID = requestID
        request?(requestID)
    }

    /// Only a reply to the request in flight counts, as with the item list.
    public func receive(_ reply: ThawProfileReplies.Listing) {
        guard let pendingRequestID, reply.requestID == pendingRequestID else { return }
        switch reply.profiles {
        case let .success(profiles):
            self.profiles = profiles
            problem = nil
            activeProfileID = reply.activeProfileID
            if let active = reply.activeProfileID {
                onActiveProfile?(active)
            }
        case let .failure(.thaw(_, details)):
            problem = details
        }
        onAnswer?()
    }
}
