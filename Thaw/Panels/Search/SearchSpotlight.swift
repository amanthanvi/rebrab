//
//  SearchSpotlight.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Outlines the real item of Search's highlighted row, but only while the panel is presented. It keeps one task, replaced at each
/// change, so a slow answer can't turn an outline back on after the panel closed, and presenting resyncs it, so a panel that
/// reopens on the same row outlines that row again.
@MainActor
final class SearchSpotlight {
    private let spotlighting: () -> (any MenuBarItemSpotlighting)?
    private var task: Task<Void, Never>?
    private var isPresented = false
    /// The identity of the highlighted row's item, nil for a row that isn't an item.
    private var wanted: String?
    /// The identity this follower has an outline up for.
    private(set) var lit: String?

    /// How long a new highlight waits before its outline is asked for: Search is busy walking the bar itself as it opens and
    /// as the highlight moves, and a second walk right behind it is wasted. Moving through rows quickly asks for none.
    private let settleDelay: Duration

    init(
        settleDelay: Duration = .milliseconds(150),
        spotlighting: @escaping () -> (any MenuBarItemSpotlighting)? = { MenuBarPresentationProvider.itemSpotlighting }
    ) {
        self.settleDelay = settleDelay
        self.spotlighting = spotlighting
    }

    /// The panel is shown: outline the highlighted row again, whether or not it changed since the panel closed.
    func present(identifier: String?) {
        isPresented = true
        wanted = identifier
        sync()
    }

    /// The panel closed: nothing stays outlined, and a task still waiting for an answer can't light anything. Does nothing
    /// when Search wasn't presented, so it never clears an outline some other surface (a Layout tile) put up.
    func dismiss() {
        guard isPresented else { return }
        isPresented = false
        task?.cancel()
        task = nil
        lit = nil
        spotlighting()?.clearSpotlight()
    }

    /// The highlighted row changed.
    func select(identifier: String?) {
        wanted = identifier
        if isPresented { sync() }
    }

    private func sync() {
        task?.cancel()
        let target = wanted
        guard let spotlighting = spotlighting() else { return }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            if let previous = lit, previous != target {
                lit = nil
                await spotlighting.setItemSpotlighted(false, forItemIdentifier: previous)
            }
            guard let target, isPresented, !Task.isCancelled else { return }
            if settleDelay > .zero {
                try? await Task.sleep(for: settleDelay)
                guard isPresented, !Task.isCancelled else { return }
            }
            let landed = await spotlighting.setItemSpotlighted(true, forItemIdentifier: target)
            if Task.isCancelled || !isPresented {
                // Closed, or replaced, while the outline was going up: put it out again.
                if landed { await spotlighting.setItemSpotlighted(false, forItemIdentifier: target) }
                return
            }
            lit = landed ? target : nil
        }
    }
}
