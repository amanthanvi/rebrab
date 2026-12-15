//
//  LayoutBackups+StoppedWork.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

nonisolated extension LayoutBackups {
    /// What Restore or Rebuild stopped as it asked for its turn of the lane (#473).
    enum StoppedWork: Equatable {
        case swap, profileChange, swapAndProfileChange

        init?(swap: Bool, profileChange: Bool) {
            switch (swap, profileChange) {
            case (true, true): self = .swapAndProfileChange
            case (true, false): self = .swap
            case (false, true): self = .profileChange
            case (false, false): return nil
            }
        }

        var phrase: String {
            switch self {
            case .swap: String(localized: "the swap in progress", comment: "The object of “Rebrab stopped %@”, in the case that sentence needs.")
            case .profileChange: String(localized: "the profile change in progress", comment: "The object of “Rebrab stopped %@”, in the case that sentence needs.")
            case .swapAndProfileChange: String(localized: "the swap and the profile change in progress", comment: "The object of “Rebrab stopped %@”, in the case that sentence needs.")
            }
        }
    }
}

nonisolated extension LayoutBackups.RestoreError {
    /// reason, said with what was stopped first. A trade back says only that (it's the bigger change), and a swap kept
    /// after only a swap was stopped is the same swap.
    static func afterStopping(_ stopped: LayoutBackups.StoppedWork?, _ reason: Self) -> Self {
        guard let stopped else { return reason }
        switch reason {
        case .tradedBack, .stoppedFirst: return reason
        case .swapKept where stopped == .swap: return reason
        default: return .stoppedFirst(stopped, then: reason)
        }
    }

    /// What Restore says once it's out of the lane: nil when it wrote, or has an item to note; otherwise that nothing
    /// changed, after what the lane stopped first, as Rebuild says it in the lane (#473).
    static func nothingChangedAfterRestore(_ outcome: LayoutBackups.Outcome, stopped: LayoutBackups.StoppedWork?, manual: Bool) -> Self? {
        guard outcome.changedNothing, outcome.inOverflow.isEmpty, outcome.offBar.isEmpty, outcome.absent == 0 else { return nil }
        return afterStopping(stopped, .nothingChanged(manualVisible: manual))
    }

    /// What Restore or Rebuild says when it stopped a request in progress and then didn't apply its layout. It says the
    /// request was stopped, not that the bar changed.
    static func stoppedFirstDescription(_ stopped: String, then reason: Self) -> String {
        if let refused = stoppedThenRefused(stopped, reason) { return refused }
        return switch reason {
        case .nothingChanged(manualVisible: true):
            String(localized: "Rebrab stopped \(stopped). The layout then needed no change: with Manual arrangement, Rebrab leaves the Visible order to you.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .nothingChanged(manualVisible: false):
            String(localized: "Rebrab stopped \(stopped). The menu bar then already matched, or Rebrab couldn’t write the order.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case let .swapKept(why):
            String(localized: "Rebrab stopped \(stopped), then kept the swap, because the swapped sections couldn’t be traded back first: \(why).", comment: "The first %@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both. The second is why, already translated.")
        case .noSavedLayout:
            String(localized: "Rebrab stopped \(stopped). There was no saved layout to rebuild after that.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        // Not thrown after the stops (the backup's refusals come before them; a trade back and a stop say their own), or
        // said by stoppedThenRefused.
        case .unreadable, .backupFailed, .backupTooLarge, .backupFolderUnwritable, .backupInvalid, .layoutUnreadable, .tradedBack,
             .stoppedFirst, .cancelled, .layoutChangedBeforeApply, .stoodDown, .noTableGrant, .journalUnreadable, .barUnreadable,
             .spacerAliasUnproved:
            String(localized: "Rebrab stopped \(stopped), but didn’t apply the layout.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        }
    }

    /// The refusals in the lane and the apply that can follow the stops; nil for the rest.
    private static func stoppedThenRefused(_ stopped: String, _ reason: Self) -> String? {
        switch reason {
        case .cancelled:
            String(localized: "Rebrab stopped \(stopped), and then another layout change replaced this one before it finished.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .layoutChangedBeforeApply:
            String(localized: "Rebrab stopped \(stopped), but the menu bar changed while it was getting ready, so it didn’t apply the layout. Try again.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case let .stoodDown(why):
            String(localized: "Rebrab stopped \(stopped), but then stepped back from the menu bar (\(why)), so it didn’t apply the layout.", comment: "The first %@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both. The second is why, already translated.")
        case .noTableGrant:
            String(localized: "Rebrab stopped \(stopped), but can’t change the menu bar order without access to its order file, so it didn’t apply the layout.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .journalUnreadable:
            String(localized: "Rebrab stopped \(stopped), but its record of its menu bar changes can’t be read, so it didn’t apply the layout.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .barUnreadable(hidden: true):
            String(localized: "Rebrab stopped \(stopped), but can’t read the menu bar while it’s hidden, so it didn’t apply the layout. Turn off automatic hiding in Settings › Displays › Spaces, or in System Settings › Menu Bar, then try again.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .barUnreadable(hidden: false):
            String(localized: "Rebrab stopped \(stopped), but can’t read the menu bar right now, so it didn’t apply the layout.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .spacerAliasUnproved:
            String(localized: "Rebrab stopped \(stopped), but the backup names an old spacer that Rebrab can no longer identify, so it didn’t apply the layout.", comment: "%@ is what Rebrab stopped: the swap in progress, the profile change in progress, or both.")
        case .unreadable, .backupFailed, .backupTooLarge, .backupFolderUnwritable, .backupInvalid, .layoutUnreadable, .tradedBack,
             .stoppedFirst, .nothingChanged, .swapKept, .noSavedLayout:
            nil
        }
    }
}
