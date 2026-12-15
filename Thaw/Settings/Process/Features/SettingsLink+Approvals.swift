//
//  SettingsLink+Approvals.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// Privacy edits and their acknowledgements on the running app's Settings link.
@MainActor
enum ApprovalsSettingsLink {
    static let edit = "privacy.editApprovals"
    static let snapshot = "privacy.approvalsSnapshot"
    static let maxRequestBytes = 8 * 1024

    // At six JSON bytes per escaped input byte, a literal Remove still fits in the request budget.
    private static let maxLiteralRemovalBytes = 1024

    /// Whether a Remove of a row no longer stored may be asked for: the one decision the pane's "Remove again" and the
    /// app's own check share (r3 §3). Malformed and oversized identifiers fail it; only Off or the app's quit releases
    /// what they hold.
    nonisolated static func acceptsLiteralRemoval(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.utf8.count <= 255
            && identifier == identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            && identifier.rangeOfCharacter(from: .controlCharacters) == nil
    }

    nonisolated enum Pin: Codable, Equatable, Hashable, Sendable {
        case team(String)
        case codeHash(String)

        var isValid: Bool {
            switch self {
            case let .team(team):
                team.utf8.count == 10 && team.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) }
            case let .codeHash(hash):
                hash.utf8.count == 40 && hash.utf8.allSatisfy {
                    (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                }
            }
        }

        func matches(_ identity: SettingsURISender) -> Bool {
            switch self {
            case let .team(team): identity.matchesGrant(storedTeamIdentifier: team, storedCodeHash: nil)
            case let .codeHash(hash): identity.matchesGrant(storedTeamIdentifier: nil, storedCodeHash: hash)
            }
        }
    }

    nonisolated enum Edit: Codable, Equatable, Sendable {
        case add(bundleID: String, signingID: String, pin: Pin)
        case remove(bundleID: String)
        /// Turns "Let apps change settings" on or off in the app (#414). Off ends Menu Bar Access too.
        case setSwitch(on: Bool)
        /// Ends Menu Bar Access without changing the list or the switch (#415).
        case endAccess
    }

    nonisolated struct SnapshotRow: Codable, Equatable, Sendable {
        let bundleID: String
        let pin: Pin?

        /// Rows are the stored bytes: two spellings Swift calls equal are two rows (#416).
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.bundleID.utf8.elementsEqual(rhs.bundleID.utf8) && lhs.pin == rhs.pin
        }
    }

    nonisolated struct Snapshot: Codable, Equatable, Sendable {
        let rows: [SnapshotRow]
        /// The switch as the app reads it when it admits a link (#414). Settings shows the switch only from a snapshot.
        let isEnabled: Bool
    }

    nonisolated enum Outcome: Codable, Equatable, Sendable {
        case committed(Snapshot)
        case refused(EditError)
        case unconfirmed
    }

    nonisolated struct SnapshotRequest: Codable, Sendable {}

    private nonisolated struct StoredRemoval: Codable, Sendable {
        let storedIdentifierDigest: Data
    }

    nonisolated enum EditError: String, Codable, LocalizedError {
        case invalid
        case unapprovable
        case alreadyAllowed
        case snapshotTooLarge
        /// Another approvals change, or a reset, is still being made in the app.
        case busy
        /// Add while the app has "Let apps change settings" off.
        case switchedOff
        /// Remove of a row that is no longer listed and that nothing registered under it still needs (#416).
        case notListed

        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Choose an application with a valid code signature.")
            case .unapprovable: String(localized: "Script hosts and pass-through tools can’t be approved.")
            case .alreadyAllowed: String(localized: "This app is already allowed.")
            case .snapshotTooLarge: String(localized: "The approved apps list is too large to confirm this change.")
            case .busy: String(localized: "Another change to app approvals is still being made. Try again.")
            case .switchedOff: String(localized: "Turn on ‘Let apps change settings’ before adding an app.")
            case .notListed: String(localized: "This app is no longer listed, and no reveal hold or Spaces request it made is still active.")
            }
        }
    }

    struct StoredApprovals: Equatable {
        var members: [String]
        var teams: [String: String]
        var hashes: [String: String]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.members.elementsEqual(rhs.members) { $0.utf8.elementsEqual($1.utf8) }
                && lhs.teams == rhs.teams && lhs.hashes == rhs.hashes
        }

        func snapshot(isEnabled: Bool) -> Snapshot {
            Snapshot(rows: members.map { id in
                SnapshotRow(bundleID: id, pin: teams[id].map(Pin.team) ?? hashes[id].map(Pin.codeHash))
            }, isEnabled: isEnabled)
        }

        static func read() -> Self {
            Self(
                members: SettingsURIHandler.getWhitelist(),
                teams: SettingsURIHandler.loadIdentityMap(.settingsURISigningIdentities),
                hashes: SettingsURIHandler.loadIdentityMap(.settingsURICodeHashes)
            )
        }
    }

    static func app(
        gate: SettingsURIApprovalGate = .shared,
        deputyGrants: SettingsURIDeputyGrants = .shared,
        consent: SettingsURIOrdinaryConsent = .shared
    ) -> SettingsAppFeature {
        app(context: Context(gate: gate, deputyGrants: deputyGrants, consent: consent))
    }

    static func app(context: Context) -> SettingsAppFeature {
        SettingsAppFeature(immediateRequests: [
            edit: { payload in
                do {
                    let change = try decodeEdit(payload)
                    return try commit(change, context: context)
                } catch is UncertainEdit {
                    // The app acted on part of it: the pane marks it unconfirmed, as it does in the app, with no error text.
                    guard let encoded = SettingsLinkPayload.encode(Outcome.unconfirmed) else {
                        throw SettingsRequestError.unreadable
                    }
                    return encoded
                } catch let refusal as EditError {
                    guard let encoded = SettingsLinkPayload.encode(Outcome.refused(refusal)) else {
                        throw SettingsRequestError.unreadable
                    }
                    return encoded
                }
            },
            snapshot: { payload in
                guard payload.count <= maxRequestBytes,
                      SettingsLinkPayload.decode(SnapshotRequest.self, from: payload) != nil,
                      let encoded = SettingsLinkPayload.encode(appSnapshot(context: context)) else {
                    throw SettingsRequestError.unreadable
                }
                return encoded
            },
        ])
    }

    /// What the app reads for Privacy: the stored rows and the effective switch, through the readers admission uses.
    static func appSnapshot(context: Context = Context()) -> Snapshot {
        context.read().snapshot(isEnabled: context.isEnabled())
    }

    static func requestEdit(_ change: Edit, through remote: SettingsRemote, patience: Duration) async throws -> Outcome {
        if case let .remove(bundleID) = change, bundleID.utf8.count > maxLiteralRemovalBytes {
            // Oversized legacy rows still appear in snapshots. Refer back to the exact bytes the app already stores.
            let removal = StoredRemoval(storedIdentifierDigest: identifierDigest(bundleID))
            return try await remote.request(edit, removal, patience: patience)
        }
        return try await remote.request(edit, change, patience: patience)
    }

    private static func decodeEdit(_ payload: Data) throws -> Edit {
        guard payload.count <= maxRequestBytes else { throw SettingsRequestError.unreadable }
        if let change = SettingsLinkPayload.decode(Edit.self, from: payload) { return change }
        guard let removal = SettingsLinkPayload.decode(StoredRemoval.self, from: payload),
              removal.storedIdentifierDigest.count == SHA256.Digest.byteCount else { throw SettingsRequestError.unreadable }
        guard let identifier = SettingsURIHandler.getWhitelist().first(where: {
            $0.utf8.count > maxLiteralRemovalBytes && identifierDigest($0) == removal.storedIdentifierDigest
        }) else { throw EditError.invalid }
        return .remove(bundleID: identifier)
    }

    private static func identifierDigest(_ identifier: String) -> Data {
        Data(SHA256.hash(data: Data(identifier.utf8)))
    }

    static func child(_ settings: PrivacySettings) -> SettingsChildFeature {
        SettingsChildFeature(reload: { [weak settings] in settings?.approvalEdits.reload() })
    }

    static func notifyListChanged() {
        SettingsURIHandler.settingsChangeNotificationCenter.post(name: .settingsURIWhitelistDidChange, object: nil)
    }
}
