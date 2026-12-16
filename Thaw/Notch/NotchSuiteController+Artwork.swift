//
//  NotchSuiteController+Artwork.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import NotchNowPlaying

extension NotchSuiteController {
    /// No catalogue service in fixtures, previews or the scripted fallback. Installing this
    /// observer grants no consent. Only this host can obtain a permit for the current track.
    func connectArtwork(_ module: NowPlayingModule, access: NotchModuleAccess) {
        guard let controller = module.controller, TestingLaunchOptions.nowPlayingFixture == nil else { return }
        let input = ArtworkLookup.Input(
            track: { [weak controller] in controller.flatMap { ArtworkLookup.Track.missing(from: $0) } },
            isVisible: { [weak self, weak controller] in
                guard let self, let controller, let island, isRunning, !isHoldingShows,
                      focusQuiet.state == .known(quiet: false) else { return false }
                let visible = island.visibleModules(includingCompact: !controller.showsVisualizerInEar)
                return modulesDrawn(by: visible).contains(NowPlayingModule.moduleID)
            },
            show: { [weak controller] in controller?.setMissingCover($0, for: $1) }
        )
        let client = ArtworkClient.live(budget: artworkBudget, store: settings.store, module: access)
        let lookup = ArtworkLookup(store: settings.store, client: client, input: input)
        artworkLookup = lookup
        controller.artworkInputsChanged = { [weak lookup] in lookup?.update() }
        lookup.start()
    }

    func disconnectArtwork(_ module: NowPlayingModule) {
        module.controller?.artworkInputsChanged = nil
        artworkLookup?.stop()
        artworkLookup = nil
    }
}
