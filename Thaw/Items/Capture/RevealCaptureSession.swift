//
//  RevealCaptureSession.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// Reveals hidden items one batch at a time and crops each batch from one screenshot pair.
/// It stops at the first batch that may not publish, and never publishes itself: commit does.
@MainActor
struct RevealCaptureSession {
    /// The live bar as a grouped reveal reads it, so a test can script the
    /// reveal's settle and its screenshot without a screen.
    struct Sources {
        /// The revealed members that reached stable bounds, paired with the
        /// request they answer. See waitForRevealedItems(matching:clock:read:).
        let settledItems: @MainActor ([MenuBarItem]) async -> [(requested: MenuBarItem, live: MenuBarItem)]
        /// The wait between stable AX bounds and fully rendered glyphs at those bounds.
        /// Says which of the items, by position, were still changing at the end of it.
        let renderSettle: @MainActor ([MenuBarItem]) async -> PixelSettle
        let reader: any MenuBarCaptureReading

        /// Asked right before each batch's reveal, since the hiding method can
        /// change while a pass is suspended between batches.
        var mayReveal: @MainActor () -> Bool = { true }
    }

    typealias RevealedPairs = [(requested: MenuBarItem, live: MenuBarItem)]

    let sources: Sources
    let displayID: CGDirectDisplayID
    let reveal: @MainActor (String) -> Void
    let conceal: @MainActor (String) -> Void
    /// Returns once no item move is running, since a reveal during a move reflows the bar under the drag.
    let waitWhileMoving: @MainActor () async -> Void
    /// Whether the screen is locked, logged under the step that asks; a lock ends the session.
    let isLocked: @MainActor (String) -> Bool
    let cropper: AXBoundsCropper
    let shouldSkip: @Sendable (MenuBarItem) -> Bool
    /// Admits a settled batch right before its screenshot, with the pairs it may photograph: Capture Hidden Items keeps
    /// none behind a reveal lock now (02#1), and none skips the batch. Nil ends the session without taking pixels.
    let admit: @MainActor (RevealedPairs) -> (admission: CapturePublicationAdmission, pairs: RevealedPairs)?
    /// Publishes one cropped batch with nothing awaited since the screenshot, and returns the pairs it kept. Nil ends the
    /// session; it never returns an empty list.
    let commit: @MainActor (AXBoundsCropper.CapturePass, RevealedPairs, CapturePublicationAdmission) -> RevealedPairs?
    /// Takes a batch's open items right before their reveal, and returns those that may show and what ends their lease once
    /// the batch is concealed: Capture in a Layout or preview host leases what that host's own Unlock opens (#499).
    var lease: @MainActor ([MenuBarItem]) -> (items: [MenuBarItem], end: @MainActor () -> Void) = { ($0, {}) }

    /// - Returns: The items of the batches the session got through: kept by commit, or never drawn when revealed.
    ///   A batch it stopped at, or never reached, and an item admit or commit took out, are left out.
    /// - Parameter isScreened: Asked of each batch's items at its turn: one a lock covers then isn't revealed, so a batch
    ///   left with none is skipped with no wait, and its retakes aren't used up (02#1).
    @discardableResult
    func capture(_ batches: [[MenuBarItem]], isScreened: @MainActor (MenuBarItem) -> Bool = { _ in false }) async -> [MenuBarItem] {
        var reached = [MenuBarItem]()
        for planned in batches {
            await waitWhileMoving()
            guard !Task.isCancelled, !isLocked("revealing capture batch"), sources.mayReveal() else { return reached }
            let open = planned.filter { !isScreened($0) }
            guard !open.isEmpty else { continue }
            let (batch, endLease) = lease(open)
            // Declared first, so it runs after the conceals below.
            defer { endLease() }
            guard !batch.isEmpty else { continue }

            batch.forEach { reveal($0.uniqueIdentifier) }
            defer { batch.forEach { conceal($0.uniqueIdentifier) } }

            let firstRead = await sources.settledItems(batch)
            guard !isLocked("capture reveal completed") else { return reached }
            guard !firstRead.isEmpty else {
                reached += batch
                continue
            }

            // AX bounds stabilize before MenuBarAgent finishes drawing the revealed glyphs, so the batch settles once.
            let (revealed, pixelSettle) = await settleAtFinalFrames(firstRead)
            guard !Task.isCancelled, !isLocked("settled capture batch") else { return reached }

            // Admitted now, with nothing awaited before the screenshot. The reveal's own restriction rebuild moves the
            // layout generation, so an earlier admission would reject every batch. What it leaves out is still concealed.
            guard let (admission, admitted) = admit(revealed) else { return reached }
            // A batch a lock left nothing of takes no screenshot; the section's next batch goes on.
            guard !admitted.isEmpty else { continue }

            // One hosting and one strip screenshot for the batch, on the fixed display, so every crop comes from one
            // instant of the bar. These were revealed here, so none is concealed and each is cut where it is drawn.
            let request = AXBoundsCropper.Request(
                items: admitted.map { ($0.live, $0.live.bounds) },
                displayID: displayID,
                validateFreshBounds: true,
                seatsOnDrawnBar: true
            )
            var captureResult = await cropper.crop(request, using: sources.reader, skipping: shouldSkip)
            let changing = Set(revealed.indices.filter { pixelSettle.mayBeChanging(at: $0) }.map { revealed[$0].live.tag })
            Self.dropCutOffPictures(from: &captureResult, amongChanging: changing)

            guard let kept = commit(captureResult, admitted, admission) else { return reached }
            // A pair a lock or a lease's end took out isn't reached, so its retake isn't used up.
            let pruned = Set(revealed.map(\.requested.tag)).subtracting(kept.map(\.requested.tag))
            reached += batch.filter { !pruned.contains($0.tag) }
        }
        return reached
    }

    /// Settles a revealed batch where it ends up. Native hiding rebuilds the bar, so an item can move after its
    /// first read; when one did, the batch settles again at the new frames.
    /// The second value says which of the pairs returned, by position, were still changing there.
    private func settleAtFinalFrames(_ firstRead: RevealedPairs) async -> (RevealedPairs, PixelSettle) {
        let settled = await sources.renderSettle(firstRead.map(\.live))
        guard !Task.isCancelled else { return (firstRead, settled) }
        // Only what appeared: an item that never drew would cost another full wait.
        let reread = await sources.settledItems(firstRead.map(\.requested))
        guard Self.anyRevealMoved(from: firstRead, to: reread) else { return (firstRead, settled) }
        MenuBarItemImageCache.diagLog.debug("grouped reveal capture: items moved after their first read; settling again where they ended up")
        return await (reread, sources.renderSettle(reread.map(\.live)))
    }

    /// Takes out the pictures, of the items whose pixels were still changing at the screenshot, whose ink runs
    /// into their left or right edge: such a picture is most likely the icon caught while it slides in. Either
    /// sign alone is not enough. An icon that keeps redrawing never settles, and one can draw to its edge.
    private static nonisolated func dropCutOffPictures(
        from pass: inout AXBoundsCropper.CapturePass,
        amongChanging changing: Set<MenuBarItemTag>
    ) {
        let cutOff = pass.captured.filter {
            changing.contains($0.key)
                && (MenuBarItemImageCache.isClippedAtLeadingEdge($0.value) || MenuBarItemImageCache.isClippedAtTrailingEdge($0.value))
        }.keys
        guard !cutOff.isEmpty else { return }
        for tag in cutOff {
            pass.captured[tag] = nil
        }
        pass.recoveredItems.removeAll { cutOff.contains($0.tag) }
        MenuBarItemImageCache.diagLog.debug(
            "grouped reveal capture: pixels were still changing and \(cutOff.count) picture(s) are cut off at an edge; not publishing \(cutOff.map(\.description).sorted())"
        )
    }

    /// Whether a second read put any item of the first somewhere else.
    private static nonisolated func anyRevealMoved(from first: RevealedPairs, to second: RevealedPairs) -> Bool {
        let earlier = Dictionary(first.map { ($0.requested.uniqueIdentifier, $0.live.bounds) }, uniquingKeysWith: { first, _ in first })
        return second.contains { pair in
            earlier[pair.requested.uniqueIdentifier].map { !AXCropRules.hasStableCaptureBounds(before: $0, after: pair.live.bounds) } ?? false
        }
    }
}

extension RevealCaptureSession {
    /// Convenience initializer binding token-scoped reveal/conceal closures to `controller`
    /// so capture cleanup ends only its own grantless token without cancelling an overlapping
    /// user open's grant (keeps synthesized memberwise initializer intact for tests).
    init(
        sources: Sources,
        displayID: CGDirectDisplayID,
        controller: any MenuBarSectionControlling,
        waitWhileMoving: @escaping @MainActor () async -> Void,
        isLocked: @escaping @MainActor (String) -> Bool,
        cropper: AXBoundsCropper,
        shouldSkip: @escaping @Sendable (MenuBarItem) -> Bool,
        admit: @escaping @MainActor (RevealedPairs) -> (admission: CapturePublicationAdmission, pairs: RevealedPairs)?,
        commit: @escaping @MainActor (AXBoundsCropper.CapturePass, RevealedPairs, CapturePublicationAdmission) -> RevealedPairs?,
        lease: @escaping @MainActor ([MenuBarItem]) -> (items: [MenuBarItem], end: @MainActor () -> Void) = { ($0, {}) }
    ) {
        var tokens: [String: UInt64] = [:]
        self.init(
            sources: sources,
            displayID: displayID,
            reveal: { tokens[$0] = controller.beginTemporaryItemReveal($0, grantID: nil) },
            conceal: {
                if let token = tokens.removeValue(forKey: $0) {
                    controller.endTemporaryItemReveal($0, token: token)
                }
            },
            waitWhileMoving: waitWhileMoving,
            isLocked: isLocked,
            cropper: cropper,
            shouldSkip: shouldSkip,
            admit: admit,
            commit: commit,
            lease: lease
        )
    }
}
