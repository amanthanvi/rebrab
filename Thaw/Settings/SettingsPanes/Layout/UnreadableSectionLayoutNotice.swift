//
//  UnreadableSectionLayoutNotice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// #474: Layout's notice while the saved section layout is held, which keeps every layout change from being saved, with
/// Set Aside… (RebrabSectionController+RecordHold). Beside #460's notice, in the Layout pane and window, both in the app's
/// own process, where the controller is. Each copy follows the hold (MenuBarManager.layoutHold), so Set Aside in one hides
/// the other. Names no item, group or app.
struct UnreadableSectionLayoutNotice: View {
    @Environment(AppState.self) private var appState
    @State private var confirms = false
    @State private var errorMessage: String?
    @State private var copy: URL?

    var body: some View {
        let hold = appState.menuBarManager.layoutHold
        if hold != nil || copy != nil {
            let newer = hold?.newerVersion == true
            VStack(alignment: .leading, spacing: ThawSpacing.inset) {
                if hold != nil {
                    SettingsWarningPill(
                        title: LocalizedStringResource(String.LocalizationValue(HeldLayoutText.pill(newer: newer))),
                        message: LocalizedStringResource(String.LocalizationValue(HeldLayoutText.message(newer: newer))),
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .orange,
                        actionTitle: "Set Aside…"
                    ) {
                        errorMessage = nil
                        confirms = true
                    }
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let copy {
                    copied(copy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alert(Text(verbatim: HeldLayoutText.confirmationTitle), isPresented: $confirms) {
                Button("Set Aside") { setAside() }
                Button("Cancel", role: .cancel) {
                    // Closing the alert is all Cancel does; the saved layout stays as it is.
                }
            } message: {
                Text(verbatim: HeldLayoutText.confirmation(newer: newer))
            }
        }
    }

    private func copied(_ url: URL) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ThawSpacing.compact) {
            Text("Set aside. The copy is in the SetAside folder in ~/Library/Application Support/Rebrab.")
                .font(ThawType.footnote)
                .foregroundStyle(ThawInk.supporting)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(.settingsGlass)
        }
    }

    /// Only on the person's click, through the confirmation.
    private func setAside() {
        let outcome = Self.outcome { try appState.menuBarManager.setAsideHeldLayout() }
        copy = outcome.copy ?? copy
        errorMessage = outcome.error
    }

    /// What Set Aside's click comes to: the copy to show, or what went wrong, in its own words. Neither when nothing was
    /// held any more (Set Aside from the other notice came first): that's a quiet no-op.
    static func outcome(_ setAside: () throws -> URL?) -> (copy: URL?, error: String?) {
        do {
            return (try setAside(), nil)
        } catch is SetAsideCopy.Failure {
            return (nil, HeldLayoutText.setAsideFailure)
        } catch RebrabSectionController.RecordSetAsideRefusal.notHeld {
            return (nil, nil)
        } catch RebrabSectionController.RecordSetAsideRefusal.saveFailed {
            return (nil, HeldLayoutText.setAsideSaveFailure)
        } catch {
            // The Settings process refuses (no notice offers it there); nothing was changed.
            return (nil, HeldLayoutText.setAsideNotDone)
        }
    }
}

/// #474 in the panes outside Layout that a held saved layout refuses (Profiles, Tools' layout backups), in whichever
/// process shows them, the Settings window's own included, where no controller runs: what the hold means, and a way to
/// Layout, which the app shows with its notice and Set Aside. It reads the saved bytes there; nothing here writes.
struct HeldLayoutElsewhereNotice: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let newer = Self.heldNewer(hold: appState.menuBarManager.layoutHold, isSettingsProcess: GroupFolders.isSettingsProcess) {
            SettingsWarningPill(
                title: LocalizedStringResource(String.LocalizationValue(HeldLayoutText.pill(newer: newer))),
                message: LocalizedStringResource(String.LocalizationValue(HeldLayoutText.elsewhereNotice(newer: newer))),
                systemImage: "exclamationmark.triangle.fill",
                tint: .orange,
                actionTitle: "Open Layout"
            ) {
                SettingsSearchNavigation.selectSidebarPane(.menuBarLayout, navigationState: appState.navigationState)
            }
        }
    }

    /// Whether a newer version saved the held layout; nil when nothing is held. The app's controller says; in the Settings
    /// window's own process, where none runs, the saved bytes do.
    static func heldNewer(hold: RebrabSectionController.RecordHold?, isSettingsProcess: Bool, defaults: UserDefaults = Defaults.store) -> Bool? {
        if let hold { return hold.newerVersion }
        guard isSettingsProcess else { return nil }
        switch SectionLayoutRecord.loadState(from: defaults) {
        case .newerVersion: return true
        case .unreadable: return false
        case .absent, .loaded: return nil
        }
    }
}
