//
//  MenuBarItemImageCache+HiddenItemCapture.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// How a capture the user asked for went.
nonisolated struct HiddenItemCaptureResult: Equatable {
    /// A name this capture got no new picture for, with the item ids behind it: a name shows only while none is screened.
    nonisolated struct Missing: Equatable {
        let name: String
        var ids: [String] = []
    }

    let captured: Int
    let total: Int
    /// The items this capture got no new picture of, by name.
    let missing: [Missing]
    /// The items left alone because their picture was already good.
    let kept: Int
    /// macOS had no room on the bar, so nothing was revealed: a revealed item would stay behind its overflow arrow.
    let barIsFull: Bool
    /// A hidden section was behind the reveal lock, so its items were left out: never how many, nor their names (02#1).
    var hasLockedSections = false
    /// The host listed a hidden item its own Unlock couldn't lease, so it was left out, never named (#499).
    var hasLeftOutItems = false
    /// The ids of every item counted in `total` and `kept`: while one is screened, the counts aren't given. Only
    /// `hiddenItemCaptureResult` fills it.
    var counted: Set<String> = []

    init(captured: Int, total: Int, missing: [Missing], kept: Int = 0, barIsFull: Bool = false) {
        self.captured = captured
        self.total = total
        self.missing = missing
        self.kept = kept
        self.barIsFull = barIsFull
    }

    static let fullBar = HiddenItemCaptureResult(captured: 0, total: 0, missing: [], barIsFull: true)

    /// Tallies items as (id, name, got a new picture), with kept items counted apart. The same
    /// name lists once, with every id behind it, since an app's items can share one.
    static func tally(_ items: [(id: String, name: String, hasImage: Bool)], kept: Int = 0) -> HiddenItemCaptureResult {
        var missing: [Missing] = []
        for item in items where !item.hasImage {
            if let index = missing.firstIndex(where: { $0.name == item.name }) {
                missing[index].ids.append(item.id)
            } else {
                missing.append(Missing(name: item.name, ids: [item.id]))
            }
        }
        return HiddenItemCaptureResult(captured: items.count(where: \.hasImage), total: items.count, missing: missing, kept: kept)
    }
}

/// A name with no ids, which never shows.
nonisolated extension HiddenItemCaptureResult.Missing: ExpressibleByStringLiteral {
    init(stringLiteral name: String) {
        self.init(name: name)
    }
}

extension MenuBarItemImageCache {
    /// The only pass that reveals hidden items for a picture, with either hiding method.
    /// Under Native hiding each reveal makes macOS rebuild the bar. host is the Layout or preview host it was pressed in,
    /// whose own Unlock it may lease (#499).
    @MainActor
    func captureHiddenItems(retakingAll: Bool = false, host: RevealGate.CaptureHost? = nil) async -> HiddenItemCaptureResult? {
        guard let appState else { return nil }
        defer {
            withExtendedLifetime(appState) { /* Only keeps appState alive to here. */ }
        }
        return await concealedPrewarm(host: host).captureHiddenItems(retakingAll: retakingAll)
    }

    /// Whether Capture Hidden Items would give a hidden item its first good picture.
    @MainActor
    var hiddenItemsNeedPictures: Bool {
        appState != nil && concealedPrewarm().hiddenItemsNeedPictures
    }

    /// Counts kept and attempted pictures using identities that survive a rebuilt menu bar.
    /// Known pictures stay counted even when Native hiding makes their parked frames narrow.
    static nonisolated func hiddenItemCaptureResult(
        items: [MenuBarItem], alreadyGood: Set<MenuBarItemTag>, newlyCaptured: Set<MenuBarItemTag>
    ) -> HiddenItemCaptureResult {
        let pictured = alreadyGood.union(newlyCaptured)
        let items = items.filter {
            Self.isCapturable($0) && !$0.tag.isControlCenterGovernable
                && (!Self.isBlankItem($0.bounds) || Self.isTag($0.tag, in: pictured))
        }
        let attempted = items.filter { !Self.isTag($0.tag, in: alreadyGood) || Self.isTag($0.tag, in: newlyCaptured) }
        var result = HiddenItemCaptureResult.tally(
            attempted.map { (id: $0.uniqueIdentifier, name: $0.displayName, hasImage: Self.isTag($0.tag, in: newlyCaptured)) },
            kept: items.count - attempted.count
        )
        result.counted = Set(items.map(\.uniqueIdentifier))
        return result
    }

    /// Whether a pass captured tag. A reveal can rebuild the bar, so a window ID
    /// that changed during the pass doesn't count against a non-system item.
    static nonisolated func isTag(_ tag: MenuBarItemTag, in captured: Set<MenuBarItemTag>) -> Bool {
        captured.contains(tag) || (!tag.isSystemItem && captured.contains { $0.matchesIgnoringWindowID(tag) })
    }
}
