//
//  ConfirmationBannerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A13: the Off and End confirmations acknowledge the action while the pane that sent it is up; they end with the pane,
/// the next action, or a refresh that shows the switch on (#414, #415).
@MainActor
@Suite("Confirmation banners follow the action and pane (A13)", .serialized, .scratchDefaults)
struct ConfirmationBannerTests {
    typealias Link = ApprovalsSettingsLink

    private func inApp(_ stores: PrivacyStores) -> PrivacyApprovalsCoordinator {
        let context = stores.context()
        return PrivacyApprovalsCoordinator(
            isDetached: false,
            editInApp: { try Link.editInApp($0, context: context) },
            readInApp: { Link.appSnapshot(context: context) },
            install: { _ in }
        )
    }

    @Test("Each banner clears on dismissal, on the next action, and on a refresh that shows On")
    func confirmationBannersFollowTheActionAndPane() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        let coordinator = inApp(stores)
        coordinator.paneDidAppear()

        #expect(coordinator.submit(.setSwitch(on: false)))
        #expect(coordinator.banner == .switchedOff)
        coordinator.paneDidDisappear()
        #expect(coordinator.banner == nil, "dismissal")

        coordinator.paneDidAppear()
        #expect(coordinator.end())
        #expect(coordinator.banner == .accessEnded)
        #expect(coordinator.submit(.setSwitch(on: true)))
        #expect(coordinator.banner == nil, "the next action")

        #expect(coordinator.submit(.setSwitch(on: false)))
        #expect(coordinator.banner == .switchedOff)
        // Another writer turns it on; the refresh after the acknowledgement shows On.
        Defaults.set(true, forKey: .settingsURIEnabled)
        coordinator.refresh()
        #expect(coordinator.banner == nil, "a refresh showing On")
    }

    @Test("An acknowledgement that arrives after the pane closed and opened again shows no banner")
    func bannerIsFencedByAppearance() async throws {
        let pipe = PrivacyPipe()
        let coordinator = pipe.coordinator()
        #expect(await settingsLinkWait { pipe.lastID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.canEdit })

        #expect(coordinator.end())
        #expect(await settingsLinkWait { pipe.edits == [.endAccess] })
        coordinator.paneDidDisappear()
        coordinator.paneDidAppear()
        try pipe.reply(to: Link.edit, with: Link.Outcome.committed(.init(rows: [], isEnabled: true)))
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(coordinator.banner == nil)
        #expect(coordinator.unconfirmed.isEmpty, "the result still settles")
    }
}
