//
//  HiddenItemsPlacement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where hidden items open: the one choice setup asks for, and an update asks for once.
nonisolated enum HiddenItemsPlacement: String, CaseIterable, Identifiable {
    /// In the Rebrab Bar, below the menu bar.
    case bar
    /// Beside the other icons, where macOS folds what doesn't fit behind ».
    case menuBar

    var id: String {
        rawValue
    }

    /// A display's settings under this choice. Turning the Bar on puts it under the icon, unless a place was picked.
    func applied(to configuration: DisplayThawBarConfiguration) -> DisplayThawBarConfiguration {
        guard configuration.opensHiddenItems else { return configuration }
        switch self {
        case .bar:
            guard !configuration.useThawBar else { return configuration }
            let location = configuration.thawBarLocation == .dynamic ? .thawIcon : configuration.thawBarLocation
            return configuration.withUseThawBar(true).withThawBarLocation(location)
        case .menuBar:
            return configuration.withUseThawBar(false)
        }
    }
}

private nonisolated extension DisplayThawBarConfiguration {
    /// False where hidden items always show in the menu bar, so nothing opens and there is nothing to place.
    var opensHiddenItems: Bool {
        useThawBar || !alwaysShowHiddenItems
    }
}

extension DisplaySettingsManager {
    /// Where hidden items open now, or nil when displays differ: someone who set them apart is never asked to undo it.
    var hiddenItemsPlacement: HiddenItemsPlacement? {
        guard !NewDisplayBarSeed.isOn(in: store) else { return nil }
        let choices = Set(([globalConfiguration] + configurations.values).filter(\.opensHiddenItems).map(\.useThawBar))
        guard choices.count == 1, let usesBar = choices.first else { return nil }
        return usesBar ? .bar : .menuBar
    }

    /// Whether an update still has to ask. "Off" was stored for every display without anyone choosing it, so it says
    /// nothing; a Bar that is on anywhere was somebody's choice.
    var owesPlacementQuestion: Bool {
        !hasAskedForPlacement && hiddenItemsPlacement == .menuBar
    }

    /// What the question starts on, or nil when it isn't asked: the Bar the first time, the choice in use after that.
    var suggestedPlacement: HiddenItemsPlacement? {
        hiddenItemsPlacement.map { hasAskedForPlacement ? $0 : .bar }
    }

    private var hasAskedForPlacement: Bool {
        store.bool(forKey: Defaults.Key.hiddenItemsPlacementAsked.rawValue)
    }

    /// Applies the answer to every display and to the template new ones start from.
    func choosePlacement(_ placement: HiddenItemsPlacement) {
        noteAskedForPlacement()
        guard placement != hiddenItemsPlacement else { return }
        globalConfiguration = placement.applied(to: globalConfiguration)
        configurations = configurations.mapValues(placement.applied)
    }

    /// Settles the question, answered or not, so it never comes back.
    func noteAskedForPlacement() {
        guard !hasAskedForPlacement else { return }
        store.set(true, forKey: Defaults.Key.hiddenItemsPlacementAsked.rawValue)
    }
}
