//
//  LayoutGroupEditScreen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The reveal lock's part in a group edit made in a Layout host, a tile's menu or Search's (MB-SEC-056; 02#2, 06#1).
///
/// Screening changes what is shown, never what is stored. An edit takes its members, and any name it stores, from every
/// item, screened or not; only what it names is screened. An edit that involves an item behind a lock for the host is
/// refused before it writes: it asks nothing, records no undo step and names no item.
@MainActor
struct LayoutGroupEditScreen {
    /// Whether the host may not list the item.
    let isScreened: (String) -> Bool
    /// Shows a refusal; nil shows none.
    let post: ((LayoutBarFeedbackCenter.Refusal) -> Void)?

    /// Nothing screened: every edit goes ahead.
    static var open: LayoutGroupEditScreen {
        LayoutGroupEditScreen(isScreened: { _ in false }, post: nil)
    }

    init(isScreened: @escaping (String) -> Bool, post: ((LayoutBarFeedbackCenter.Refusal) -> Void)?) {
        self.isScreened = isScreened
        self.post = post
    }

    /// The screen of Layout host presentationID; nil is the global answer, as in Search (06#8). A refusal shows in Search's
    /// HUD while Search is up, as its other refusals do, and in Layout's notice otherwise.
    init(appState: AppState, presentationID: UUID?) {
        let gate = appState.menuBarManager.revealGate
        self.init(isScreened: { gate.isScreened($0, for: presentationID) }, post: { [weak appState] refusal in
            if appState?.navigationState.isSearchPresented == true {
                RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\(refusal.title)")
            } else {
                appState?.layoutFeedback.post(refusal)
            }
        })
    }

    /// Whether every item may be edited now: none is behind a lock for the host. A menu disables an entry that can only be
    /// refused; `admits` is still the guard when one is chosen, since the lock can change while the menu is open.
    func mayEdit(_ items: [MenuBarItem]) -> Bool {
        !items.contains { isScreened($0.uniqueIdentifier) }
    }

    /// Whether an edit involving items may go ahead now. If not, the refusal is posted and the caller writes nothing.
    func admits(_ items: [MenuBarItem]) -> Bool {
        guard !mayEdit(items) else { return true }
        post?(Self.refusal())
        return false
    }

    /// The refusal of an edit that involves an item behind a lock: it names no item and no app.
    static func refusal() -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(localized: "Can’t change a group with locked items", comment: "Title shown when a Layout group edit involves an item behind the reveal lock"),
            message: String(localized: "Unlock the section first to change this group.", comment: "Explanation shown when a Layout group edit involves an item behind the reveal lock")
        )
    }
}
