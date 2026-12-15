//
//  RevealGate+Types.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import LocalAuthentication
import MenuBarModel

/// Where a reveal of Hidden or Always Hidden comes from, which decides whether a locked section asks
/// for Touch ID or the password (MB-SEC-056).
enum RevealOrigin {
    /// A click, hotkey, URL, App Intent, swap or search activation: a locked section asks once.
    case request
    /// A hover, scroll or swipe: a locked section never asks and stays hidden; during Zen nothing shows (MB-REV-016).
    case gesture
    /// Rebrab's own reveals (module holds, Always Show, alerts, captures, triggers): a locked section
    /// never asks and stays hidden.
    case automatic
}

/// What the reveal lock (MB-SEC-056) is made of: how it asks, its switches, its clocks and its grants.
extension RevealGate {
    /// How the gate asks. Tests replace it.
    struct Evaluator {
        /// Whether macOS can ask now (Touch ID, the login password or a paired Watch).
        var canAuthenticate: @MainActor () -> Bool
        /// Whether macOS would offer Touch ID, for the words the switch uses.
        var offersTouchID: @MainActor () -> Bool
        var authenticate: @MainActor (_ reason: String) async -> Outcome
    }

    enum Outcome: Equatable {
        case granted
        /// The person dismissed the dialog.
        case cancelled
        /// macOS or Rebrab took the dialog down (another app's, a quit, a relock).
        case dismissed
        /// macOS can't ask now: no password set, or no way to show the dialog. Turning a lock off needs nothing then.
        case unavailable
        /// Anything else macOS reported.
        case failed
    }

    /// Outcome of one interactive authorization prompt plus the single monotonic timestamp
    /// captured when authentication completed, so coalesced waiters share one absolute deadline.
    struct AuthorizationResult: Equatable {
        let outcome: Outcome
        let authenticatedAt: ContinuousClock.Instant?
    }

    /// App-coordinator reply for a Settings preview unlock (MB-SEC-056), carrying the single
    /// absolute monotonic deadline from authentication completion and the coordinator's lock
    /// epoch. Cross-process revocations travel as ordered link messages (`RevealLockSettingsLink.revoked`).
    nonisolated struct UnlockConfirmation: Codable, Equatable, Sendable {
        let granted: Bool
        let deadline: ContinuousClock.Instant?
        let lockEpoch: Int

        static let denied = UnlockConfirmation(
            granted: false,
            deadline: nil,
            lockEpoch: 0
        )
    }

    /// What a dialog is for. Requests for the same purpose share one; another purpose waits its turn.
    enum Purpose: Equatable {
        case reveal
        case turnOff
    }

    /// The two switches, kept outside profiles and backups so a profile apply can't turn a lock off.
    struct Settings {
        static let hiddenKey = "RebrabRevealLockHidden"
        static let alwaysHiddenKey = "RebrabRevealLockAlwaysHidden"
        /// Counts the times a lock was turned on. A grant counts only in the epoch it was given in, which no clock change
        /// can move.
        static let epochKey = "RebrabRevealLockEpoch"

        let defaults: UserDefaults

        func locks(_ section: MenuBarSectionName) -> Bool {
            switch section {
            case .visible: false
            case .hidden: defaults.bool(forKey: Self.hiddenKey)
            case .alwaysHidden: defaults.bool(forKey: Self.alwaysHiddenKey)
            }
        }

        /// Whether any lock is on, unlocked or not. Read as is by the writers that list every app's items.
        var isAnyLockOn: Bool {
            locks(.hidden) || locks(.alwaysHidden)
        }

        var epoch: Int {
            defaults.integer(forKey: Self.epochKey)
        }

        func setLocks(_ locks: Bool, _ section: MenuBarSectionName) {
            switch section {
            case .visible: return
            case .hidden: defaults.set(locks, forKey: Self.hiddenKey)
            case .alwaysHidden: defaults.set(locks, forKey: Self.alwaysHiddenKey)
            }
            if locks {
                defaults.set(epoch + 1, forKey: Self.epochKey)
            }
        }
    }

    /// The monotonic clock grants run on. Tests replace it.
    struct Clocks {
        var uptime: @MainActor () -> ContinuousClock.Instant = { .now }
        var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        /// Optional thread-safe uptime source for off-main `PressCommitGate` read-time
        /// deadline checks in tests using a virtual clock.
        var nonisolatedUptime: (@Sendable () -> ContinuousClock.Instant)?
    }

    /// One unlock: good in the lock epoch it was given in, until its own deadline.
    struct Grant: Equatable {
        /// Identity minted per grant (`nextGrantID`), unique within a gate, so grants minted in the same epoch or even at
        /// the same clock instant are told apart: an item press's grant, a swap's Hidden grant (#429).
        var id: UInt64 = 0
        var epoch: Int
        var deadline: ContinuousClock.Instant
        /// True when minted directly after interactive authentication (absolute 5-minute window
        /// that may outlive an in-place open); false when derived without prompting (capped at
        /// the covering grant's deadline and ended when its presentation or open ends).
        var isAuthenticated: Bool = false
    }

    /// Explicit, non-ambient one-shot token attributing a swap's own `prepare()` hide (and the synchronous
    /// Rebrab Bar close it triggers) to `consumeSwapGrantDuringOwnHide`. Ordinary `hide()` / `close()` pass `nil`.
    @MainActor
    final class OwnSwapHideToken {
        let id: UUID
        private var remainingUses: Int

        init(id: UUID = UUID(), uses: Int = 1) {
            self.id = id
            remainingUses = uses
        }

        func consume(matching activeID: UUID?) -> Bool {
            guard remainingUses > 0, id == activeID else { return false }
            remainingUses -= 1
            return true
        }

        func invalidate() {
            remainingUses = 0
        }
    }

    /// Per-operation authorization for one swap or swap-back invocation (MB-SEC-056, wringer 01#8).
    /// Captured by value in ``SwapEnvironment`` so overlapping requests cannot clobber each other.
    enum SwapAuthorization: Equatable {
        /// Requested while Hidden had no configured lock, or under a specific live global section grant
        /// (never a presentation grant). Bound to the gate's `swapRelockRevision` at mint so any subsequent
        /// benign relock or section revocation ends it.
        case whileUnlocked(
            gateID: ObjectIdentifier,
            epoch: Int,
            securityGeneration: Int,
            grantID: UInt64?,
            grantDeadline: ContinuousClock.Instant?,
            mintedRelockRevision: Int
        )
        /// A `.whileUnlocked` token whose live global Hidden grant was ended specifically by this operation's
        /// own `prepare()` hiding revealed sections. Valid only until its original deadline while epoch,
        /// `securityGeneration`, and post-hide `swapRelockRevision` stay unchanged (so any later relock —
        /// including an empty-slot `relock()`, a presentation close revoking another section, or a new grant —
        /// ends it).
        case consumedByOwnHide(
            gateID: ObjectIdentifier,
            epoch: Int,
            securityGeneration: Int,
            grantID: UInt64,
            deadline: ContinuousClock.Instant,
            relockRevisionAfterHide: Int
        )
        /// Requested while Hidden was locked and authenticated via Touch ID or the login password.
        case authenticated(
            gateID: ObjectIdentifier,
            epoch: Int,
            securityGeneration: Int,
            deadline: ContinuousClock.Instant
        )

        var gateID: ObjectIdentifier {
            switch self {
            case let .whileUnlocked(gateID, _, _, _, _, _),
                 let .consumedByOwnHide(gateID, _, _, _, _, _),
                 let .authenticated(gateID, _, _, _):
                gateID
            }
        }
    }

    /// Whether a grant still counts: given in the current lock epoch, and before its own deadline.
    func isCurrent(_ grant: Grant?) -> Bool {
        guard let grant else { return false }
        return grant.epoch == settings.epoch && clocks.uptime() < grant.deadline
    }

    /// Current monotonic uptime for bounding remote confirmation deadlines.
    func currentUptime() -> ContinuousClock.Instant {
        clocks.uptime()
    }

    /// Whether `(key, id)` identifies a current grant minted directly by interactive authentication.
    func isAuthenticatedItemGrant(key: String, id: UInt64) -> Bool {
        guard let grant = itemGrants[key]?.first(where: { $0.id == id }) else { return false }
        return grant.isAuthenticated && isCurrent(grant)
    }

    /// Convenience wrapper returning only the prompt outcome.
    func authorize(_ purpose: Purpose) async -> Outcome {
        await authorizeResult(purpose).outcome
    }

    /// Whether the section is behind the lock now, for everything but a presentation's own reads (`isLocked(_:for:)`):
    /// it never reads a presentation grant (06#8).
    func isLocked(_ section: MenuBarSectionName) -> Bool {
        settings.locks(section) && !isCurrent(sectionGrants[section])
    }

    /// Whether the item (a record key) was opened on its own after asking, and may still show.
    func isOpenedItem(_ key: String) -> Bool {
        itemGrants[key]?.contains(where: isCurrent) == true
    }

    /// The sections behind the lock now, for lists that leave their items out.
    var lockedSections: Set<MenuBarSectionName> {
        // Read so SwiftUI redraws when a grant, a switch or the screening revision (a layout commit) changes.
        _ = (sectionGrants, settingsRevision, screeningRevision)
        return Set(MenuBarSectionName.allCases.filter(isLocked))
    }

    /// Whether any lock is on, unlocked or not.
    var isAnyLockOn: Bool {
        settings.isAnyLockOn
    }

    /// The sections a reveal shows. Showing Visible (the Rebrab icon) reveals Hidden, as the controller does, and
    /// revealing Always Hidden also shows Hidden.
    nonisolated static func sectionsShown(revealing section: MenuBarSectionName) -> [MenuBarSectionName] {
        section == .alwaysHidden ? [.hidden, .alwaysHidden] : [.hidden]
    }

    /// The locked sections a reveal of section would show.
    func lockedSections(revealing section: MenuBarSectionName) -> [MenuBarSectionName] {
        Self.sectionsShown(revealing: section).filter(isLocked)
    }

    /// What a granted dialog unlocks for a reveal: every section it shows that a lock is on for.
    func needed(_ sections: [MenuBarSectionName]) -> [MenuBarSectionName] {
        sections.filter(settings.locks)
    }
}

/// LAContext isn't Sendable; its invalidate() may be called from any thread, which a cancellation handler needs.
private nonisolated final class ContextBox: @unchecked Sendable {
    let context = LAContext()
}

extension RevealGate.Evaluator {
    /// LocalAuthentication's device-owner check: Touch ID where there is a sensor and the lid is open,
    /// otherwise the login password (or a paired Watch). A fresh context each time, so no answer is reused.
    static var localAuthentication: Self {
        Self(
            canAuthenticate: {
                LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
            },
            offersTouchID: {
                let context = LAContext()
                _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
                return context.biometryType == .touchID
            },
            authenticate: { reason in
                let box = ContextBox()
                let context = box.context
                return await withTaskCancellationHandler {
                    do {
                        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .granted : .failed
                    } catch let error as LAError {
                        switch error.code {
                        case .userCancel, .userFallback:
                            return .cancelled
                        case .appCancel, .systemCancel:
                            return .dismissed
                        case .notInteractive, .passcodeNotSet:
                            return .unavailable
                        default:
                            return .failed
                        }
                    } catch {
                        return .failed
                    }
                } onCancel: {
                    // A relock takes the dialog down.
                    box.context.invalidate()
                }
            }
        )
    }
}
