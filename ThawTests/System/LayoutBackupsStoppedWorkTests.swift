//
//  LayoutBackupsStoppedWorkTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// #473 N-3: which refusals are said with the swap or profile change the lane stopped (D4, D5), Restore's "nothing
/// changed" after the lane (S1), and that none of them says nothing was changed (D7). Pure: no app state.
@Suite("Restore and Rebuild after a stop")
struct LayoutBackupsStoppedWorkTests {
    typealias RestoreError = LayoutBackups.RestoreError

    @Test("A refusal is said with what was stopped, but a trade back says its own, and a swap kept after only a swap was stopped is that swap")
    func afterStopping() {
        let kept = RestoreError.swapKept("why")
        #expect(RestoreError.afterStopping(nil, .noTableGrant) == .noTableGrant, "nothing stopped")
        #expect(RestoreError.afterStopping(.swap, kept) == kept, "D4: the same swap")
        #expect(RestoreError.afterStopping(.profileChange, kept) == .stoppedFirst(.profileChange, then: kept))
        #expect(RestoreError.afterStopping(.swapAndProfileChange, kept) == .stoppedFirst(.swapAndProfileChange, then: kept))
        let tradedBack = RestoreError.tradedBack(then: .cancelled)
        #expect(RestoreError.afterStopping(.profileChange, tradedBack) == tradedBack, "D5: the trade back is the bigger change")
    }

    @Test("Restore's nothing changed after the lane is said with what the lane stopped", arguments: [true, false])
    func nothingChangedAfterRestore(manual: Bool) {
        let nothing = LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0)
        let said = RestoreError.nothingChanged(manualVisible: manual)
        #expect(RestoreError.nothingChangedAfterRestore(nothing, stopped: .profileChange, manual: manual) == .stoppedFirst(.profileChange, then: said))
        #expect(RestoreError.nothingChangedAfterRestore(nothing, stopped: .swap, manual: manual) == .stoppedFirst(.swap, then: said))
        #expect(RestoreError.nothingChangedAfterRestore(nothing, stopped: nil, manual: manual) == said, "nothing stopped")
        let wrote = LayoutBackups.Outcome(keysWritten: 2, sectionsChanged: 0, absent: 0)
        #expect(RestoreError.nothingChangedAfterRestore(wrote, stopped: .profileChange, manual: manual) == nil, "control: it wrote")
    }

    @Test("No refusal said with a stop says that nothing was changed (D7)")
    func noStoppedRefusalSaysNothingChanged() {
        let reasons: [RestoreError] = [
            .unreadable, .spacerAliasUnproved, .noTableGrant, .stoodDown("why"), .journalUnreadable, .cancelled, .noSavedLayout,
            .barUnreadable(hidden: true), .barUnreadable(hidden: false), .nothingChanged(manualVisible: true),
            .nothingChanged(manualVisible: false), .swapKept("why"), .backupFailed, .backupTooLarge, .backupFolderUnwritable,
            .backupInvalid, .layoutChangedBeforeApply, .layoutUnreadable,
        ]
        for stopped in [LayoutBackups.StoppedWork.swap, .profileChange, .swapAndProfileChange] {
            for reason in reasons {
                let error = RestoreError.afterStopping(stopped, reason)
                guard case .stoppedFirst = error else { continue }
                let text = error.errorDescription ?? ""
                #expect(text.contains("Rebrab stopped \(stopped.phrase)"), "\(stopped) then \(reason)")
                #expect(!text.contains("Nothing was changed") && !text.contains("changed nothing"), "\(stopped) then \(reason): \(text)")
            }
        }
    }
}
