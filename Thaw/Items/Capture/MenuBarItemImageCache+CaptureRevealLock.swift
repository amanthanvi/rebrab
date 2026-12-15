//
//  MenuBarItemImageCache+CaptureRevealLock.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarModel

/// Capture Hidden Items and the reveal lock (MB-SEC-056, 02#1). Its prewarm reveals and tallies only screened items, and a
/// lock that comes on while a batch settles or is photographed takes the batch's locked items out twice: right before the
/// screenshot (`admit`), so no picture of them is cut, and again before anything is published (`commit`), so the ledger,
/// the invalidations, the pictures and the tally never take them in. The session's own `defer` still conceals everything it
/// revealed.
///
/// The opened-item capture photographs an item a press opened, once its menu closes. A press opens an item behind a lock on
/// an item grant, which outlasts the press's own hide of its section, so that commit publishes only what no lock screens or
/// a current item grant opens (`mayPublishOpened`), by the requested and the live item.
extension MenuBarItemImageCache {
    /// Whether an opened item's picture may be published: no lock screens it, or a current item grant opens it.
    static func mayPublishOpened(_ item: MenuBarItem, by gate: RevealGate) -> Bool {
        !gate.isScreened(item.uniqueIdentifier) || gate.isOpenedItem(SectionLayoutRecord.key(item.uniqueIdentifier))
    }

    /// The pairs of a revealed batch whose requested and live items are both open now: by lease, while that very lease is
    /// current, for a requested item it leased, and by the global lock for every other.
    static func unscreened(
        _ pairs: RevealCaptureSession.RevealedPairs,
        by gate: RevealGate,
        lease: RevealGate.CaptureLease? = nil
    ) -> RevealCaptureSession.RevealedPairs {
        pairs.filter { pair in
            let requested = pair.requested.uniqueIdentifier, live = pair.live.uniqueIdentifier
            guard let lease, lease.keys.contains(SectionLayoutRecord.key(requested)) else {
                return !gate.isScreened(requested) && !gate.isScreened(live)
            }
            return gate.isCaptureLeased(requested, by: lease) && gate.isCapturable(live, in: lease.host)
        }
    }

    /// Admits a settled batch right before its screenshot, keeping its open pairs: none, for no screenshot, when a lock
    /// left none. Nil, stopping the session, when a move is running or the display switched while the reveal settled.
    func admitRevealedBatch(
        _ pairs: RevealCaptureSession.RevealedPairs,
        admittedDisplayID: CGDirectDisplayID?,
        appState: AppState,
        lease: RevealGate.CaptureLease? = nil
    ) -> (admission: CapturePublicationAdmission, pairs: RevealCaptureSession.RevealedPairs)? {
        let open = Self.unscreened(pairs, by: appState.menuBarManager.revealGate, lease: lease)
        let admission = CapturePublicationPolicy.admit(layout: appState.itemManager.layoutPublication, displayID: admittedDisplayID)
        guard !open.isEmpty else {
            Self.diagLog.debug("grouped reveal capture: every item of the batch is behind a reveal lock now; skipping it")
            return (admission, [])
        }
        if let rejection = publicationRejection(of: admission, appState: appState, ignoreRecentMove: true, isRecapturePass: false) {
            Self.diagLog.debug("grouped reveal capture: not capturing batch, stopping (\(rejection.logToken))")
            return nil
        }
        return (admission, open)
    }

    /// Publishes a revealed batch's open pairs, with the pass kept to them, and returns them. Nil, publishing nothing, when
    /// none is left or the batch was rejected; never an empty list.
    func commitUnscreenedBatch(
        _ pass: CapturePass,
        revealed: RevealCaptureSession.RevealedPairs,
        admission: CapturePublicationAdmission,
        appState: AppState,
        lease: RevealGate.CaptureLease? = nil
    ) -> RevealCaptureSession.RevealedPairs? {
        let open = Self.unscreened(revealed, by: appState.menuBarManager.revealGate, lease: lease)
        guard !open.isEmpty else {
            Self.diagLog.debug("grouped reveal capture: every item of the batch went behind a reveal lock; publishing nothing")
            return nil
        }
        return commitRevealedBatch(pass.keeping(Set(open.map(\.live.tag))), revealed: open, admission: admission, appState: appState) ? open : nil
    }

    /// The reveal loop of captureConcealedItemsByGroupedReveal(_:controller:displayID:scale:host:), one batch after another,
    /// stopping at the first batch that may not publish, or once the target's host isn't the opening pressed.
    ///
    /// admittedDisplayID is the item cache's display when the caller chose
    /// displayID. It is not re-read per batch: pixels are taken from
    /// displayID whatever happens, so a display switch while a reveal settles
    /// must reject the batch rather than become its new baseline.
    func captureRevealBatches(
        _ batches: [[MenuBarItem]],
        controller: any MenuBarSectionControlling,
        target: RevealCaptureTarget,
        appState: AppState,
        sources: RevealCaptureSession.Sources
    ) async -> [MenuBarItem] {
        let gate = appState.menuBarManager.revealGate
        var sources = sources
        let mayReveal = sources.mayReveal
        sources.mayReveal = { mayReveal() && gate.isPressing(target.host) }
        // The batch's lease, read by its admit and commit, and ended once its items are concealed.
        var lease: RevealGate.CaptureLease?
        let session = RevealCaptureSession(
            sources: sources,
            displayID: target.displayID,
            controller: controller,
            waitWhileMoving: { await self.moveActivity?.waitUntilIdle() },
            isLocked: { self.skipCaptureWhileScreenLocked($0) },
            cropper: boundsCropper,
            shouldSkip: { self.shouldSkipCapture(for: $0) },
            admit: { self.admitRevealedBatch($0, admittedDisplayID: target.admittedDisplayID, appState: appState, lease: lease) },
            commit: { self.commitUnscreenedBatch($0, revealed: $1, admission: $2, appState: appState, lease: lease) },
            lease: { open in
                guard let host = target.host else { return (open, {}) }
                lease = gate.beginCaptureLease(open.map(\.uniqueIdentifier), for: host)
                let keys = lease?.keys ?? []
                // What needed a lease and got none stays concealed.
                let batch = open.filter {
                    gate.captureCoverage(of: $0.uniqueIdentifier, in: host.id)?.isEmpty == true
                        || keys.contains(SectionLayoutRecord.key($0.uniqueIdentifier))
                }
                return (batch, {
                    if let id = lease?.id { gate.endCaptureLease(id) }
                    lease = nil
                })
            }
        )
        return await session.capture(batches) { item in
            target.host.map { !gate.isCapturable(item.uniqueIdentifier, in: $0.id) } ?? gate.isScreened(item.uniqueIdentifier)
        }
    }

    /// The prewarm over this cache and the live bar. Only Capture Hidden Items runs it. With a host, it lists and reveals
    /// what that host's list shows and its own Unlock can lease, and only while the host is the opening pressed (#499).
    func concealedPrewarm(host: RevealGate.CaptureHost? = nil) -> RevealCapturePrewarm {
        RevealCapturePrewarm(
            slot: prewarmSlot,
            isLocked: { self.skipCaptureWhileScreenLocked($0) },
            mayReveal: { ConcealedPrewarmGate.mayReveal(for: self.appState) && self.appState?.menuBarManager.revealGate.isPressing(host) == true },
            sectionItems: { section in self.appState.map { self.capturableItems(in: section, appState: $0, host: host) } },
            displayID: {
                self.appState?.itemManager.itemDisplayID ?? Bridging.activeMenuBarDisplayID
            },
            isNativeOverflowActive: { self.appState?.menuBarManager.sectionController.isNativeOverflowActive(on: $0) == true },
            cachedImage: { self.image(for: $0) },
            wouldAttemptCapture: { self.wouldAttemptCapture(of: $0) },
            forgetFailures: { self.clearCaptureFailures(tags: $0) },
            captureSection: { items, displayID in
                guard let controller = self.appState?.menuBarManager.sectionController else { return [] }
                let scale = NSScreen.screen(for: displayID)?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
                // A blank or chevron-width entry the reveal cannot better is dropped, so the
                // Layout thumbnail falls back to the app icon.
                return await self.captureConcealedItemsByGroupedReveal(
                    items, controller: controller, displayID: displayID, scale: scale, host: host
                )
            },
            save: { self.saveToDisk() },
            hasLockedSections: { self.appState.map { RevealCapturePrewarm.hasLockedSection($0.menuBarManager.revealGate, for: host?.id) } ?? false },
            hasLeftOutItems: {
                guard let host, let appState = self.appState else { return false }
                let listed = DisplayedItemInventory.screenedCache(appState: appState, presentationID: host.id)
                return [MenuBarSection.Name.hidden, .alwaysHidden].contains { section in
                    listed[section].contains { !appState.menuBarManager.revealGate.isCapturable($0.uniqueIdentifier, in: host.id) }
                }
            }
        )
    }

    /// The section's items as the host lists them, kept, with a host, to those it can capture.
    private func capturableItems(in section: MenuBarSection.Name, appState: AppState, host: RevealGate.CaptureHost?) -> [MenuBarItem] {
        let listed = DisplayedItemInventory.screenedCache(appState: appState, presentationID: host?.id)[section]
        guard let host else { return listed }
        return listed.filter { appState.menuBarManager.revealGate.isCapturable($0.uniqueIdentifier, in: host.id) }
    }
}

extension MenuBarItemImageCache.CapturePass {
    /// The pass with nothing of an item outside tags: no picture, invalidation, strike or forgiveness of one.
    func keeping(_ tags: Set<MenuBarItemTag>) -> Self {
        var kept = self
        kept.captured = captured.filter { tags.contains($0.key) }
        kept.unreadable = unreadable.filter { tags.contains($0.tag) }
        kept.invalidatedTags = invalidatedTags.intersection(tags)
        kept.unconditionallyInvalidatedTags = unconditionallyInvalidatedTags.intersection(tags)
        kept.failedCaptureItems = failedCaptureItems.filter { tags.contains($0.tag) }
        kept.recoveredItems = recoveredItems.filter { tags.contains($0.tag) }
        kept.forgivenTags = forgivenTags.intersection(tags)
        return kept
    }
}
