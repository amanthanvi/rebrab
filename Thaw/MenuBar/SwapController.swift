//
//  SwapController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Trades Visible and Hidden, and trades them back (MB-SEC-046; rounds 4 and 5 on #62).
///
/// - A swap saves its memory (SwapMemory, phase swapping), commits the traded sections, and writes only the arriving
///   group's order, through the guarded explicit writer, which may change no other key (SwapWriteScope). The departing
///   group's values stay as they were.
/// - A swap back trades back the items still where the swap put them (SwapSections) and writes no order: the departing
///   items come back at their places from before the swap, and the arriving ones go back to Hidden at the places the
///   swap gave them. It is confirmed by sight: the departing items that were drawn before are drawn again.
/// - One toggle at a time: a swap back while a swap lands stops it; a swap right after a swap back waits for it. A swap
///   is refused while a layout applies (a profile, a restore, Rebuild, a reset), and its commit takes the lane those
///   commit in. A Layout edit still applying is waited for, up to 5 s, or the swap is refused. A stop (a layout apply
///   starting) ends work in flight, and nothing that was waiting writes, saves or speaks after it; a clear (that
///   apply's own layout committed) ends the swap too. A relaunch reconciles a phase left mid-commit with the sections.
@MainActor
@Observable
final class SwapController {
    /// Persisted, so the button's label stays right across relaunches.
    var isSwapped = Defaults.bool(forKey: .swapActive) {
        didSet {
            guard oldValue != isSwapped else { return }
            Defaults.set(isSwapped, forKey: .swapActive)
        }
    }

    @ObservationIgnored var landing: Task<Void, Never>?
    @ObservationIgnored var restoring: Task<Void, Never>?
    /// Bumped by stop(): work begun before it stops at its next step.
    @ObservationIgnored private(set) var generation = 0
    /// How long a swap waits for a Layout edit still applying before it refuses.
    @ObservationIgnored var layoutEditWait = Duration.seconds(5)
    /// The pause before each look at whether a swap back landed (confirmBack).
    @ObservationIgnored var confirmPause = Duration.milliseconds(250)

    /// Whether a swap is landing or a swap back is writing.
    var isBusy: Bool {
        landing != nil || restoring != nil
    }

    // MARK: Toggle

    /// Swaps, or swaps back. Refusals show on screen. Returns whether it started.
    @discardableResult
    func toggle(_ env: SwapEnvironment) -> Bool {
        // First: while the saved layout is held nothing commits, so a swap or a swap back settles, prepares and writes
        // nothing, its memory included (#474).
        if let newer = env.layoutHeld() {
            env.show("exclamationmark.triangle", HeldLayoutText.swapRefused(newer: newer, back: isSwapped))
            return false
        }
        if let landing, !isSwapped {
            // A second press before the swap committed: it never happens.
            landing.cancel()
            self.landing = nil
            return true
        }
        if let restoring {
            // A swap right after a swap back waits for it, and is dropped if a stop comes first.
            let generation = generation
            Task { [weak self] in
                await restoring.value
                guard let self, self.generation == generation else { return }
                toggle(env)
            }
            return true
        }
        guard !env.layoutApplying() else {
            env.show("arrow.left.arrow.right", Self.layoutApplyingText)
            return false
        }
        // A swap left by a quit is settled first (SwapController+Reconcile); one that can't be is kept, and said.
        if landing == nil, case let .refused(reason) = reconcile(env) {
            env.show("exclamationmark.triangle", Self.keptText(reason))
            return false
        }
        return isSwapped ? swapBack(env) : swapIn(env)
    }

    /// A layout apply is starting (a profile, a reset, a restore): work in flight stops at its next step, and nothing
    /// it began writes, saves or speaks after. The memory stays until that apply's own layout commits (clear). Returns
    /// whether a swap or a swap back was in flight (#473).
    @discardableResult
    func stop() -> Bool {
        let wasInFlight = landing != nil || restoring != nil
        generation += 1
        landing?.cancel()
        landing = nil
        restoring?.cancel()
        restoring = nil
        return wasInFlight
    }

    /// The swap is over: a layout apply committed its own layout, which reassigns every item. Its memory goes.
    func clear() {
        stop()
        isSwapped = false
        SwapMemory.clear()
    }

    func isCurrent(_ generation: Int) -> Bool {
        self.generation == generation && !Task.isCancelled
    }

    // MARK: Swap

    private func swapIn(_ env: SwapEnvironment) -> Bool {
        guard let layout = env.layout() else {
            env.show("arrow.left.arrow.right", Self.notReadyText)
            return false
        }
        guard Self.swapped(layout, canHide: env.canHide) != nil else {
            env.show("arrow.left.arrow.right", String(localized: "Nothing to swap"))
            return false
        }
        let generation = generation
        let task = Task { [weak self] in
            guard let self else { return }
            await land(env, generation: generation)
        }
        landing = task
        Task { [weak self] in
            await task.value
            // A newer swap's landing isn't this one's to clear.
            if self?.landing == task { self?.landing = nil }
        }
        return true
    }

    /// The layout with Visible and Hidden traded, each group's order kept; nil when there is nothing to trade.
    static func swapped(_ layout: SwapLayout, canHide: (String) -> Bool) -> SwapLayout? {
        let order = MenuBarManager.transmutedOrder(layout.order, canHide: canHide)
        guard order[MenuBarSectionName.visible.rawValue]?.isEmpty == false || order[MenuBarSectionName.hidden.rawValue]?.isEmpty == false
        else { return nil }
        return SwapLayout(sectionMap: MenuBarManager.sectionMap(for: order), order: order)
    }

    /// Waits for a pending explicit Layout apply to end, up to layoutEditWait; whether it did.
    func layoutEditEnded(_ env: SwapEnvironment, generation: Int) async -> Bool {
        let deadline = ContinuousClock.now + layoutEditWait
        while env.layoutEditPending(), ContinuousClock.now < deadline, isCurrent(generation) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !env.layoutEditPending()
    }

    private func land(_ env: SwapEnvironment, generation: Int) async {
        let edited = await layoutEditEnded(env, generation: generation)
        guard isCurrent(generation) else { return }
        guard edited else { return env.show("arrow.left.arrow.right", Self.layoutEditText) }
        let readable = await env.barReadable()
        guard isCurrent(generation) else { return }
        guard readable else { return env.show("eye.slash", Self.barHiddenText) }
        guard let leave = await env.enterLane() else { return }
        guard let committed = await commitSwap(env, generation: generation) else { return leave() }
        leave()
        let (memory, run) = committed
        isSwapped = true
        env.show("arrow.left.arrow.right.circle.fill", String(localized: "Swapped"))
        let result = Outcome()
        let arriving = SwapSections.arriving(memory)
        let write = run { result.landing = await env.applyArrivingOrder(arriving) }
        await withTaskCancellationHandler { await write.value } onCancel: { write.cancel() }
        // After the writer's last bar read: a stop meanwhile owns what happens next.
        guard isCurrent(generation) else { return }
        let order = await env.drawnOrder()
        guard isCurrent(generation) else { return }
        SwapMemory.update {
            $0.phase = .swapped
            // A grab that couldn't be read came first: the order read may show its drop, so it's no baseline.
            $0.landedOrder = $0.unknownGrab ? nil : order
        }
        if let text = Self.landingText(result.landing, isScreened: env.isScreened, name: env.name) {
            env.show("exclamationmark.triangle", text)
        }
    }

    /// In the lane: the layout read now, the departing items' places read as the baseline the swap back is confirmed
    /// against, the memory saved (phase swapping), and the traded sections committed. Nil, with nothing saved or
    /// committed, when stopped, when a layout apply or a Layout edit started meanwhile, or when either read fails (said).
    private func commitSwap(
        _ env: SwapEnvironment,
        generation: Int
    ) async -> (SwapMemory, (@escaping @MainActor () async -> Void) -> Task<Void, Never>)? {
        guard isCurrent(generation), mayCommit(env) else { return nil }
        guard let layout = env.layout(), let swapped = Self.swapped(layout, canHide: env.canHide) else {
            env.show("arrow.left.arrow.right", Self.notReadyText)
            return nil
        }
        let visible = MenuBarSectionName.visible.rawValue
        let departing = Set(layout.sectionMap.filter { $0.value == visible && swapped.sectionMap[$0.key] != visible }.keys)
        let read = await env.drawn(departing)
        guard isCurrent(generation) else { return nil }
        // No baseline, no swap: a swap back couldn't tell what is shown again.
        guard let read else {
            env.show("eye.slash", Self.unreadText)
            return nil
        }
        guard mayCommit(env) else { return nil }
        let memory = SwapMemory(
            sectionsBefore: layout.sectionMap,
            sectionsSwapped: swapped.sectionMap,
            orderBefore: layout.order,
            placesBefore: read.filter { $0.value != .hidden },
            unconfirmable: departing.subtracting(read.keys)
        )
        let preparedMoved = env.prepare()
        var committed = false
        defer {
            if !committed {
                env.restorePrepared(preparedMoved, !isCurrent(generation))
            }
        }
        // Saved right before the commit, after the position-table scope read and final authorization check,
        // phase swapping, so a quit right after it is reconciled at the next press while a refusal saves nothing.
        guard let run = env.commitIfAuthorized(swapped, persistBeforeApply: {
            memory.save()
        }) else {
            env.show("lock", Self.hiddenLockedText)
            return nil
        }
        committed = true
        return (memory, run)
    }

    /// Whether a commit may go ahead now, in the lane, after any read: no layout apply started (a profile, a restore,
    /// Rebuild, a reset, Restore Original Layout), no Layout edit is applying and Zen Mode didn't start. Says why not.
    func mayCommit(_ env: SwapEnvironment) -> Bool {
        // First: nothing is saved over a layout this build couldn't read, the swap's memory included (#474).
        if let newer = env.layoutHeld() {
            env.show("exclamationmark.triangle", HeldLayoutText.swapRefused(newer: newer))
            return false
        }
        guard env.revealLockAllows() else {
            env.show("lock", Self.hiddenLockedText)
            return false
        }
        guard env.zenAllowsSwapIn() else {
            env.show("moon.zzz.fill", String(localized: "Zen Mode is on"))
            return false
        }
        if env.layoutApplying() {
            env.show("arrow.left.arrow.right", Self.layoutApplyingText)
            return false
        }
        if env.layoutEditPending() {
            env.show("arrow.left.arrow.right", Self.layoutEditText)
            return false
        }
        return true
    }

    static var lockedItemPlaceholder: String {
        String(localized: "a locked item")
    }

    static var lockedAppPlaceholder: String {
        String(localized: "a locked app")
    }

    /// What a landing that didn't confirm says: unscreened arriving items the writer refused and why, plus at most
    /// one generic note for any screened (locked) items without revealing their count or distinct reasons (Sol S3).
    /// Nil when it confirmed.
    static func landingText(
        _ landing: SwapLanding,
        isScreened: (String) -> Bool = { _ in false },
        name: (String) -> String
    ) -> String? {
        guard !landing.confirmed else { return nil }
        guard !landing.refused.isEmpty else {
            return String(localized: "Swapped, but the menu bar doesn’t show the new order yet.")
        }
        var unscreened: [String: String] = [:]
        var hasScreened = false
        for (item, reason) in landing.refused {
            if isScreened(item) {
                hasScreened = true
            } else {
                unscreened[item] = reason
            }
        }
        guard !unscreened.isEmpty else {
            return String(localized: "Swapped, but Rebrab couldn’t put a locked item in order.")
        }
        let names = unscreened.keys.map(name).sorted().formatted(.list(type: .and))
        let reasons = Set(unscreened.values).sorted().joined(separator: "; ")
        if hasScreened {
            return String(localized: "Swapped, but Rebrab couldn’t put \(names) in order: \(reasons). Rebrab also couldn’t put a locked item in order.")
        }
        return String(localized: "Swapped, but Rebrab couldn’t put \(names) in order: \(reasons).")
    }

    @MainActor
    private final class Outcome {
        var landing = SwapLanding(confirmed: false)
    }

    static var notReadyText: String {
        String(localized: "Swap isn’t ready yet. Try again in a moment.")
    }

    static var barHiddenText: String {
        String(localized: "The menu bar is hidden, so Rebrab can’t see where its items are. Show the bar, then swap again.")
    }

    static var unreadText: String {
        String(localized: "Rebrab couldn’t read which items are shown, so it didn’t swap. Try again in a moment.")
    }

    static var layoutApplyingText: String {
        String(localized: "A layout is being applied. Swap again in a moment.")
    }

    static var layoutEditText: String {
        String(localized: "Layout is still applying your edit. Try again in a moment.")
    }
}
