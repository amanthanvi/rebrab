//
//  ClickAttemptPolicy.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// The decisions behind one menu bar item click: which way it is delivered, how many synthetic
/// attempts the owner gets, and what follows a failed attempt.
///
/// The click itself posts events and reads the bar, so it can only run against a live menu
/// bar. These functions take plain inputs and return the decision, so the caller only acts
/// on it.
enum ClickAttemptPolicy {
    /// How many synthetic click attempts an item gets.
    ///
    /// An owner already known to ignore synthetic events gets one attempt instead of
    /// several. Retrying it only repeats the cursor warp that the user sees as the item
    /// jittering, and the extra attempts have never been what makes such an owner answer.
    /// A caller asking for no attempts still gets one.
    static func attemptBudget(ownerUnresponsive: Bool, maxAttempts: Int) -> Int {
        ownerUnresponsive ? 1 : max(1, maxAttempts)
    }

    /// How a click on a drawn item is delivered. The owner is reached once: the second way runs only when the first
    /// sent nothing. An owner that acts without opening a window, such as a toggle, looks the same as one that ignored
    /// the press, so following a delivered press with a click would switch it back.
    enum Order: Equatable {
        case clickOnly
        case clickThenPress
        case pressThenClick
    }

    /// The order for a drawn item. A real click is what the item gets from the user's own pointer, so it goes first
    /// unless a press is known to open the item. Only a plain left click on the active display's bar may be a press.
    static func order(
        button: CGMouseButton,
        modifiers: ItemClickModifiers,
        onAnotherDisplay: Bool,
        method: ConcealedItemOpenMethod?
    ) -> Order {
        guard button == .left, mayPress(modifiers: modifiers), !onAnotherDisplay else { return .clickOnly }
        return switch method {
        case .pressInPlace, .revealAndPress: .pressThenClick
        case .revealAndClick, .showMenuInPlace, nil: .clickThenPress
        }
    }

    /// Whether a reveal-and-click the owner took counts as opening the item. A plain click needs a reaction seen. A
    /// click with modifiers has no other method (ConcealedItemOpenMethod.openAttempts), so once delivered it is done:
    /// no reaction seen is not a refusal (ClickReactionVerifier).
    static func revealedClickOpened(didReact: Bool, modifiers: ItemClickModifiers) -> Bool {
        didReact || !modifiers.isEmpty
    }

    /// Whether any Accessibility press (the quiet press, an Electron item's press, the close-press for an open menu, the
    /// drawn-element press) may stand in for a click with these modifiers: only for none. A press can't carry them, so
    /// it would do the plain action instead of the modified one.
    static func mayPress(modifiers: ItemClickModifiers) -> Bool {
        modifiers.isEmpty
    }

    /// Why a click attempt failed, as far as the retry decision cares.
    enum AttemptFailure: Equatable {
        /// The failure was thrown by the event path.
        /// - indicatesUnresponsiveOwner: Whether it says the owner stayed silent.
        case event(indicatesUnresponsiveOwner: Bool)
        /// Terminal refusal (authorization revoked or identity unverified): never retry and
        /// never mark the owner unresponsive.
        case refused
        /// A click was already submitted to macOS and only its barrier acknowledgment was lost:
        /// never retry (retrying could toggle an opened menu back closed), and mark the owner unresponsive.
        case submittedUnacknowledged
        /// Anything else, such as a cancellation or an error from another layer.
        case other
    }

    /// What to do after a failed click attempt.
    struct AfterFailure: Equatable {
        /// Wait and try again. When false the attempts are spent and the failure ends the click.
        let retries: Bool
        /// Whether to mark the owner unresponsive before the failure is thrown.
        let recordsUnresponsiveOwner: Bool
        /// Whether to throw the catch-all error instead of the failure itself, because it did
        /// not come from the event path.
        let reportsCannotComplete: Bool

        static let retry = AfterFailure(
            retries: true, recordsUnresponsiveOwner: false, reportsCannotComplete: false
        )
    }

    /// Decides what follows a failed attempt.
    ///
    /// Terminal refusals stop immediately without retrying or recording in the failure ledger.
    /// Earlier ordinary failures are retried so one slow owner does not get marked on its first miss.
    static func afterFailure(attempt: Int, budget: Int, failure: AttemptFailure) -> AfterFailure {
        if failure == .refused {
            return AfterFailure(retries: false, recordsUnresponsiveOwner: false, reportsCannotComplete: false)
        }
        if failure == .submittedUnacknowledged {
            return AfterFailure(retries: false, recordsUnresponsiveOwner: true, reportsCannotComplete: false)
        }
        guard attempt >= budget else {
            return .retry
        }
        switch failure {
        case let .event(indicatesUnresponsiveOwner):
            return AfterFailure(
                retries: false, recordsUnresponsiveOwner: indicatesUnresponsiveOwner, reportsCannotComplete: false
            )
        case .refused:
            return AfterFailure(retries: false, recordsUnresponsiveOwner: false, reportsCannotComplete: false)
        case .submittedUnacknowledged:
            return AfterFailure(retries: false, recordsUnresponsiveOwner: true, reportsCannotComplete: false)
        case .other:
            return AfterFailure(retries: false, recordsUnresponsiveOwner: false, reportsCannotComplete: true)
        }
    }
}

extension MenuBarItemManager.EventError {
    /// Whether a click that failed this way certainly sent nothing, so a press, which makes its own identity check, may
    /// stand in for it. Authorization can end after the click was sent.
    var sentNothing: Bool {
        switch self {
        case .authorizationRevoked, .clickSubmittedAcknowledgmentLost: false
        default: true
        }
    }

    /// This error as the retry decision sees it.
    var attemptFailure: ClickAttemptPolicy.AttemptFailure {
        switch self {
        case .authorizationRevoked, .identityUnverified:
            .refused
        case .clickSubmittedAcknowledgmentLost:
            .submittedUnacknowledged
        default:
            .event(indicatesUnresponsiveOwner: indicatesUnresponsiveOwner)
        }
    }
}
