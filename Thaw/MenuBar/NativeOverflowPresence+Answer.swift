//
//  NativeOverflowPresence+Answer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// The engine's three-valued answer and a reader's own listing, for evidence that a display has nothing folded
/// (NS-SURF-019 plan §1): `.inactive` alone says nothing is folded only once a listing that started after the reader
/// asked has read and covered the display, and that evidence is the display's own (ReadEvidence).
extension NativeOverflowPresence {
    /// The engine's last answer for displayID, or nil before the first refresh or with no display.
    func answer(on displayID: CGDirectDisplayID?) -> NativeOverflow.State? {
        displayID.flatMap { answers[$0] }
    }

    /// The answer the section controller gives: the live controller's own filtered state, `.unknown` before setup, and
    /// any other controller's yes or no.
    static func answer(of controller: any MenuBarSectionControlling, on displayID: CGDirectDisplayID) -> NativeOverflow.State {
        if let controller = controller as? RebrabSectionController {
            return controller.filteredOverflowState(on: displayID)
        }
        if controller is InertSectionController { return .unknown }
        return controller.isNativeOverflowActive(on: displayID) ? .active(controls: []) : .inactive
    }

    /// The engine's answers as they stand, for a reader that mustn't make the engine look (the "Under the notch" page
    /// as it opens): the live controller's last reported answer for each display, read from its kept observations, so
    /// nothing warms a read, schedules a recheck or reports a change (never filteredOverflowState). A display it hasn't
    /// answered for yet is `.unknown`, which the page shows as loading until the engine's own refresh settles it.
    func refreshAnswers(displays: Set<CGDirectDisplayID>, controller: any MenuBarSectionControlling) {
        discardStaleEvidence(of: controller)
        refresh(displays: displays) { NativeOverflowPresence.reportedAnswer(of: controller, on: $0) }
    }

    /// The answer the section controller last reported, with no look of its own: the live controller's kept report
    /// (`.unknown` while hiding is unavailable, or before its first look), `.unknown` before setup, and any other
    /// controller's yes or no.
    static func reportedAnswer(of controller: any MenuBarSectionControlling, on displayID: CGDirectDisplayID) -> NativeOverflow.State {
        guard let rebrab = controller as? RebrabSectionController else { return answer(of: controller, on: displayID) }
        guard !rebrab.isHidingUnavailable else { return .unknown }
        return rebrab.overflowObservations.filters[displayID]?.reported ?? .unknown
    }

    /// Lists now, and in every listing until stopCovering, covering displayID whatever the answer is, so a reader can
    /// tell "nothing folded" from "not read". One listing at a time still: a listing in flight runs this one after it.
    /// Returns the revision the reader's evidence must start at or after, bumped first so that evidence from before the
    /// request never counts.
    @discardableResult
    func listNow(covering displayID: CGDirectDisplayID, items: [MenuBarItem], store: MechanismPositionStore) -> Int {
        let asked = revisionForRequest()
        coverAlso(displayID)
        list(items, store: store)
        return asked
    }

    /// displayID's evidence from the last listing made for it, if that listing started at or after `revision`.
    func read(on displayID: CGDirectDisplayID?, since revision: Int) -> ReadEvidence? {
        guard let displayID, let evidence = readEvidence[displayID], evidence.startedAt >= revision else { return nil }
        return evidence
    }

    /// Whether the last listing made for displayID started at or after `revision`, read, and covered it.
    func hasCurrentRead(of displayID: CGDirectDisplayID?, since revision: Int) -> Bool {
        read(on: displayID, since: revision).map { !$0.failed && $0.covered } ?? false
    }

    /// Whether the last listing made for displayID started at or after `revision` and couldn't read.
    func hasFailedRead(of displayID: CGDirectDisplayID?, since revision: Int) -> Bool {
        read(on: displayID, since: revision)?.failed ?? false
    }
}
