//
//  LayoutBarsLoading.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import MenuBarModel
import SwiftUI
import ThawCapture
import ThawUI

/// Full Layout and Simple Mode can arrange items as soon as Accessibility lists them.
/// Screen Recording only replaces the tiles' app icons with menu bar pictures.
struct LayoutBarsLoading: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppState.self) private var appState
    let itemManager: MenuBarItemManager
    @State private var phase = Phase.starting
    @State private var attempt = 0

    private let diagLog = DiagLog(category: "MenuBarLayoutPane")

    init(itemManager: MenuBarItemManager) {
        self.itemManager = itemManager
    }

    private var hasItems: Bool {
        // hasNoManagedItems is a stored Bool maintained at the cache's
        // write site, so this both skips materializing managedItems and
        // narrows what the pane observes to the answer it actually asked for.
        !itemManager.hasNoManagedItems
    }

    private var plan: PreloadPlan {
        PreloadPlan(hasItems: hasItems, hasAccessibility: appState.permissions.accessibility.hasPermission, attempt: attempt)
    }

    func body(content: Content) -> some View {
        // Let the explanation and its button set the minimum height even before any sections appear.
        ZStack {
            content
                .thawAnimation(ThawMotion.settle) { content in
                    content.opacity(hasItems ? 1 : 0.75)
                }
                .allowsHitTesting(hasItems)
                .accessibilityHidden(!hasItems)
            if !hasItems {
                loadingOverlay
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(layoutTransition)
            }
        }
        .task(id: plan) {
            await loadItemsIfNeeded()
        }
    }

    private func retry() {
        phase = .starting
        attempt += 1
    }

    @ViewBuilder
    private var loadingOverlay: some View {
        if phase == .failed {
            let problem = Problem.of(
                accessibility: appState.permissions.accessibility.hasPermission,
                controlItemsMissing: itemManager.areControlItemsMissing
            )
            if problem == .accessibilityOff {
                ThawEmptyState(
                    systemImage: "accessibility",
                    title: "Accessibility is off",
                    caption: "\(Constants.displayName) can't see your menu bar items without it. Turn it on again in System Settings \(Constants.menuArrow) Privacy & Security \(Constants.menuArrow) Accessibility."
                )
            } else if problem == .controlItemsMissing {
                ThawEmptyState(
                    systemImage: "exclamationmark.triangle",
                    title: "The section dividers are not on the menu bar yet",
                    caption: LocalizedStringResource(
                        "\(Constants.displayName) is trying to place them. If this stays for more than a few seconds, check System Settings \(Constants.menuArrow) Menu Bar for a divider that macOS has hidden.",
                        comment: "Layout pane caption while Rebrab's own dividers are off the bar. Placement usually completes on its own; System Settings only matters if macOS hid a divider."
                    ),
                    actionTitle: "Try Again",
                    action: retry
                )
            } else {
                ThawEmptyState(
                    systemImage: "menubar.rectangle",
                    title: "Couldn’t load menu bar items",
                    caption: "If the bars stay empty, quit \(Constants.displayName) and open it again.",
                    actionTitle: "Try Again",
                    action: retry
                )
            }
        } else if phase == .slow || phase == .waiting {
            ThawEmptyState(
                systemImage: "menubar.rectangle",
                title: "Still reading your menu bar…",
                caption: "Some apps take longer to respond. You can leave this window open while they finish.",
                isLoading: phase == .slow
            )
        } else {
            ThawEmptyState(
                systemImage: "menubar.rectangle",
                title: "Loading menu bar items…",
                isLoading: true
            )
        }
    }

    private var layoutTransition: AnyTransition {
        .fade(reduceMotion: reduceMotion, animation: ThawMotion.settle)
    }

    /// A change to Accessibility or a manual retry restarts the task. A change to
    /// Screen Recording must never restart an in-flight Accessibility scan.
    struct PreloadPlan: Equatable {
        var hasItems: Bool
        var hasAccessibility: Bool
        var attempt = 0

        var shouldLoad: Bool { !hasItems && hasAccessibility }
    }

    enum Problem: Equatable {
        case accessibilityOff
        case controlItemsMissing
        case unknown

        static func of(accessibility: Bool, controlItemsMissing: Bool) -> Self {
            if !accessibility { return .accessibilityOff }
            return controlItemsMissing ? .controlItemsMissing : .unknown
        }
    }

    /// Time alone cannot establish that the scan failed. After a long
    /// wait, leave the explanation in place without an endless spinner.
    enum Phase: Equatable {
        case starting
        case slow
        case waiting
        case failed
    }

    /// Join the manager's first scan without cancelling it when Layout closes.
    /// If that scan left the cache empty, ask for one more listing before taking pictures.
    static func loadOnce(
        startup: Task<Void, Never>?,
        plan: () -> PreloadPlan,
        load: () async -> Void,
        hasScreenRecording: () -> Bool,
        capture: () async -> Void
    ) async {
        let initial = plan()
        guard !Task.isCancelled, initial.shouldLoad else { return }
        await startup?.value
        let afterStartup = plan()
        guard !Task.isCancelled, afterStartup.attempt == initial.attempt, afterStartup.hasAccessibility else { return }
        if !afterStartup.hasItems { await load() }
        let current = plan()
        guard !Task.isCancelled, current.attempt == initial.attempt, current.hasAccessibility, current.hasItems, hasScreenRecording() else { return }
        await capture()
    }

    private func loadItemsIfNeeded() async {
        guard !Task.isCancelled else { return }
        phase = plan.hasAccessibility ? .starting : .failed
        guard plan.shouldLoad else { return }

        async let preload: Void = preloadLayoutCaches()
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, !hasItems else { return }
        phase = .slow
        async let _: Void = stopSpinnerIfNeeded()
        await preload
        guard !Task.isCancelled, !hasItems else { return }
        phase = .failed
        diagLog.error("Menu bar layout preload ended with no items")
    }

    private func stopSpinnerIfNeeded() async {
        try? await Task.sleep(for: .seconds(27))
        guard !Task.isCancelled, phase == .slow, !hasItems else { return }
        phase = .waiting
    }

    private func preloadLayoutCaches() async {
        await Self.loadOnce(
            startup: itemManager.initialCacheTask,
            plan: { plan },
            load: { await itemManager.cacheItemsRegardless(skipRecentMoveCheck: true) },
            hasScreenRecording: { appState.permissions.screenRecording.hasPermission && ScreenCapture.hasCachedScreenRecordingPermission },
            capture: { await appState.imageCache.recaptureNow(sections: MenuBarSection.Name.allCases) }
        )
    }
}

extension View {
    /// Fades the bars and shows the shared loading, failed, or
    /// missing-dividers state until the item cache has something to drag.
    func layoutBarsLoading(itemManager: MenuBarItemManager) -> some View {
        modifier(LayoutBarsLoading(itemManager: itemManager))
    }
}
