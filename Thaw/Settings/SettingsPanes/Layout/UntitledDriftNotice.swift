//
//  UntitledDriftNotice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// #309: Layout's notice for each app whose unnamed items changed since the user placed them (UntitledKeyDrift), with Forget
/// Missing Items. The section controller names only apps whose unnamed items sit in two or more sections, and the notice
/// lasts while the drift does. Layout shows in the app's own process (it isn't a settings-process pane), where the controller
/// is. An app with an item behind a lock isn't named, by the global lock as refusals are (MB-SEC-056, #501).
struct UntitledDriftNotice: View {
    @Environment(AppState.self) private var appState

    /// The drifted apps the notice names, and whether it left any out for an item behind a lock now.
    struct Rows: Equatable {
        let named: [LayoutBarFeedbackCenter.UntitledDrift]
        let screened: Bool
    }

    var body: some View {
        let rows = Self.rows(appState.layoutFeedback.untitledDrift, gate: appState.menuBarManager.revealGate)
        // Forgetting is an edit of the saved layout, which isn't changed while it can't be read (#474).
        let held = appState.menuBarManager.layoutHold != nil
        if !rows.named.isEmpty || rows.screened {
            VStack(alignment: .leading, spacing: ThawSpacing.inset) {
                ForEach(rows.named) { app in
                    SettingsWarningPill(
                        title: "\(app.name)'s unnamed items changed",
                        message: "\(Constants.displayName) can't tell which is which since you placed them. Check their sections.",
                        systemImage: "questionmark.square.dashed",
                        tint: .orange,
                        actionTitle: "Forget Missing Items",
                        action: { Self.forget(app.bundleID, appState: appState) }
                    )
                    .disabled(held)
                    .help(held ? HeldLayoutText.forgetMissingHelp : "")
                }
                // One pill for every app left out, so it neither names nor counts them, and offers no Forget.
                if rows.screened {
                    SettingsWarningPill(
                        title: LocalizedStringResource(
                            "Unnamed items changed",
                            comment: "Layout's notice for one or more apps with an item in a locked section whose unnamed items changed; it names and counts no app"
                        ),
                        message: LocalizedStringResource(
                            "Unlock your locked sections to see whose they are.",
                            comment: "Layout's notice about changed unnamed items of apps it doesn't name: unlocking shows which apps they belong to"
                        ),
                        systemImage: "questionmark.square.dashed",
                        tint: .orange
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Read again on each screening change, so a relock takes the app's name off at once.
    static func rows(_ drifted: [LayoutBarFeedbackCenter.UntitledDrift], gate: RevealGate) -> Rows {
        _ = gate.screeningRevision
        let named = drifted.filter { !gate.hasLockedItem(forOwner: $0.bundleID) }
        return Rows(named: named, screened: named.count < drifted.count)
    }

    /// An explicit edit, one undo step (LayoutEditUndo.forgetMissingUntitledItems). Refused for an app with an item behind
    /// a lock now: a relock since the notice was drawn took its name off, and its keys may be in the locked section. Its
    /// redo asks again.
    static func forget(_ bundleID: String, appState: AppState) {
        let gate = appState.menuBarManager.revealGate
        guard !gate.hasLockedItem(forOwner: bundleID),
              let controller = appState.menuBarManager.sectionController as? RebrabSectionController
        else { return }
        LayoutEditUndo.forgetMissingUntitledItems(of: bundleID, controller: controller, undoManager: appState.layoutUndo) { [weak appState] in
            guard gate.hasLockedItem(forOwner: bundleID) else { return true }
            appState?.layoutFeedback.post(LayoutBarFeedbackCenter.Refusal(
                title: String(localized: "Forget Missing Items"),
                message: String(localized: "Unlock your locked sections first to forget missing items.", comment: "Layout's notice when redoing Forget Missing Items is refused because the app has an item behind the reveal lock")
            ))
            return false
        }
    }
}
