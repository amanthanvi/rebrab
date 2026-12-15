//
//  HeldLayoutText.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What each surface says while the saved section layout is held (#474, RebrabSectionController+RecordHold). None of it
/// names an item, a group or a profile. A newer version's layout points to the newer version of Rebrab that saved it,
/// and never to Set Aside without saying what Set Aside costs; one that can't be read points to Layout, where Set Aside is.
nonisolated enum HeldLayoutText {
    // MARK: Layout's notice (UnreadableSectionLayoutNotice)

    static func pill(newer: Bool) -> String {
        newer
            ? String(localized: "Layout can’t be changed", comment: "Layout pill: a newer version of the app saved the section layout")
            : String(localized: "Layout can’t be read", comment: "Layout pill: the saved section layout can't be read")
    }

    static func message(newer: Bool) -> String {
        if newer {
            return String(
                localized: "A newer version of \(Constants.displayName) saved your layout. To change it, open the newer version that saved it. Until then \(Constants.displayName) won’t change your layout here, so it never saves over it. The bar uses the sections \(Constants.displayName) saved before.",
                comment: "Layout alert: a newer version saved the section layout, which this version won't save over"
            )
        }
        return String(
            localized: "\(Constants.displayName) can’t read your saved layout, so it won’t change it until you set it aside. A newer version of \(Constants.displayName) may have saved it. The bar uses the sections \(Constants.displayName) saved before.",
            comment: "Layout alert: the saved section layout can't be read, and isn't saved over until it's set aside"
        )
    }

    /// Set Aside's confirmation title.
    static var confirmationTitle: String {
        String(
            localized: "Set aside the layout \(Constants.displayName) can’t read?",
            comment: "Title of the confirmation for setting aside the saved section layout"
        )
    }

    /// Set Aside's confirmation, one sentence per line.
    static func confirmation(newer: Bool) -> String {
        var lines = [
            String(
                localized: "Your saved layout is copied, then replaced with the one the bar uses now, made from the sections \(Constants.displayName) saved before.",
                comment: "Set Aside confirmation for the section layout: what happens"
            ),
        ]
        if newer {
            lines.append(String(
                localized: "The newer version’s layout is kept only in that copy: if you open the newer version later, it won’t find it.",
                comment: "Set Aside confirmation for a section layout a newer version saved"
            ))
        }
        lines.append(String(
            localized: "To use a profile’s layout, apply that profile afterwards.",
            comment: "Set Aside confirmation for the section layout: the active profile no longer applies"
        ))
        lines.append(String(
            localized: "Afterwards you can restore a layout backup in Tools.",
            comment: "Set Aside confirmation for the section layout: the way back"
        ))
        lines.append(String(
            localized: "\(Constants.displayName) keeps a copy but can’t put it back for you.",
            comment: "Set Aside confirmation for the section layout: the copy"
        ))
        return lines.joined(separator: "\n\n")
    }

    /// Set Aside's copy wasn't written and read back.
    static var setAsideFailure: String {
        String(
            localized: "\(Constants.displayName) couldn’t make a complete copy, so it changed nothing. The copy needs the SetAside folder in ~/Library/Application Support/\(Constants.displayName) to be writable.",
            comment: "Shown when setting the section layout aside failed because its copy couldn't be written"
        )
    }

    /// Set Aside's copy was made, but the layout in use couldn't be saved in the held one's place.
    static var setAsideSaveFailure: String {
        String(
            localized: "\(Constants.displayName) made a copy, but couldn’t save the layout the bar uses, so your saved layout is unchanged. Try again, or quit and reopen \(Constants.displayName).",
            comment: "Shown when setting the section layout aside copied it but its replacement couldn't be saved"
        )
    }

    /// Set Aside refused for any other reason; nothing was changed.
    static var setAsideNotDone: String {
        String(
            localized: "\(Constants.displayName) couldn’t set your saved layout aside, so it’s unchanged.",
            comment: "Shown when setting the section layout aside was refused before it changed anything"
        )
    }

    /// The Settings window's own process: what the held layout means there, with a way to Layout, where Set Aside is.
    static func elsewhereNotice(newer: Bool) -> String {
        newer
            ? String(
                localized: "A newer version of \(Constants.displayName) saved your layout, so this version won’t change it. Layout says what you can do.",
                comment: "Settings notice outside Layout: a newer version saved the section layout"
            )
            : String(
                localized: "\(Constants.displayName) can’t read your saved layout, so it won’t change it. Layout says what you can do.",
                comment: "Settings notice outside Layout: the saved section layout can't be read"
            )
    }

    // MARK: Each surface's refusal

    /// Search's result line, a rebrab:// move's error and a kept question's answer.
    static func moveRefused(newer: Bool) -> String {
        newer
            ? String(
                localized: "A newer version of \(Constants.displayName) saved your layout, so this version can’t move items. To change your layout, open the newer version that saved it.",
                comment: "Shown when a move is refused because a newer version saved the section layout"
            )
            : String(
                localized: "\(Constants.displayName) can’t read your saved layout, so it can’t move items now. Open Layout to see why.",
                comment: "Shown when a move is refused because the saved section layout can't be read"
            )
    }

    /// Layout's own moves: a drop, a group's drop, Sort, the keyboard, a tile's menu and the selection's moves.
    static var layoutRefusal: LayoutBarFeedbackCenter.Refusal {
        .init(
            title: String(localized: "Layout can’t be changed", comment: "Title shown when a Layout move is refused because the saved layout can't be read"),
            message: String(
                localized: "\(Constants.displayName) can’t read your saved layout, so it won’t change it. The notice in Layout says why.",
                comment: "Explanation shown when a Layout move is refused because the saved layout can't be read"
            )
        )
    }

    /// A profile the person applied.
    static func profileNotApplied(newer: Bool) -> String {
        newer
            ? String(
                localized: "A newer version of \(Constants.displayName) saved your layout, so the profile’s layout wasn’t applied. To change your layout, open the newer version that saved it.",
                comment: "Profile notice: the layout wasn't applied because a newer version saved the section layout"
            )
            : String(
                localized: "\(Constants.displayName) can’t read your saved layout, so the profile’s layout wasn’t applied. Open Layout to see why.",
                comment: "Profile notice: the layout wasn't applied because the saved section layout can't be read"
            )
    }

    /// The Profiles page's update.
    static func profileNotSaved(newer: Bool) -> String {
        newer
            ? String(
                localized: "A newer version of \(Constants.displayName) saved your layout, so the profile’s layout wasn’t saved. To change your layout, open the newer version that saved it.",
                comment: "Profiles page: a profile's layout wasn't updated because a newer version saved the section layout"
            )
            : String(
                localized: "\(Constants.displayName) can’t read your saved layout, so the profile’s layout wasn’t saved. Open Layout to see why.",
                comment: "Profiles page: a profile's layout wasn't updated because the saved section layout can't be read"
            )
    }

    /// Tools' Restore, Rebuild and Reset Layout.
    static var toolsRefused: String {
        String(
            localized: "\(Constants.displayName) can’t read your saved layout, so nothing was changed. Open Layout to see why.",
            comment: "Tools: a restore, rebuild or reset was refused because the saved section layout can't be read"
        )
    }

    /// The swap's press: a swap, or a swap back of a swap left on from before.
    static func swapRefused(newer: Bool, back: Bool = false) -> String {
        switch (newer, back) {
        case (true, false):
            String(
                localized: "A newer version of \(Constants.displayName) saved your layout, so this version can’t swap. To change your layout, open the newer version that saved it.",
                comment: "Shown when a swap is refused because a newer version saved the section layout"
            )
        case (false, false):
            String(
                localized: "\(Constants.displayName) can’t read your saved layout, so it can’t swap. Open Layout to see why.",
                comment: "Shown when a swap is refused because the saved section layout can't be read"
            )
        case (true, true):
            String(
                localized: "A newer version of \(Constants.displayName) saved your layout, so this version can’t swap back. To end the swap, open the newer version that saved it, or set the layout aside in Layout: this version then starts from the sections it saved before, and keeps the newer layout only as a copy.",
                comment: "Shown when a swap back is refused because a newer version saved the section layout"
            )
        case (false, true):
            String(
                localized: "\(Constants.displayName) can’t read your saved layout, so it can’t swap back. To end the swap, set the saved layout aside in Layout.",
                comment: "Shown when a swap back is refused because the saved section layout can't be read"
            )
        }
    }

    /// Why Reset Settings, Restore Original Layout and Rebuild kept a swap while held; reads after a colon.
    static func tradeBackRefused(newer: Bool) -> String {
        newer
            ? String(
                localized: "a newer version of \(Constants.displayName) saved your layout; to end the swap, open the newer version that saved it, or set the layout aside in Layout, after which this version starts from the sections it saved before and keeps the newer layout only as a copy",
                comment: "Why a swap was kept while a newer version's section layout is held; follows a colon"
            )
            : String(
                localized: "\(Constants.displayName) can’t read your saved layout; to end the swap, set the saved layout aside in Layout",
                comment: "Why a swap was kept while the saved section layout can't be read; follows a colon"
            )
    }

    /// The way out a kept swap names when the saved record can't be read: the others (a profile, a backup, Reset Layout)
    /// are refused while it's held.
    static var tradeBackWayOut: String {
        String(
            localized: "to end it, set the saved layout aside in Layout",
            comment: "The way out a kept swap names while the saved layout can't be read; follows a semicolon"
        )
    }

    /// Folder edits that move members.
    static var folderRefusal: LayoutBarFeedbackCenter.Refusal {
        .init(
            title: String(localized: "Folder can’t change", comment: "Title shown when a folder edit that moves members is refused because the saved layout can't be read"),
            message: String(
                localized: "\(Constants.displayName) can’t read your saved layout, so nothing was changed. The notice in Layout says why.",
                comment: "Explanation shown when a folder edit is refused because the saved layout can't be read"
            )
        )
    }

    /// Forget Missing Items' help while held.
    static var forgetMissingHelp: String {
        String(
            localized: "Not available while \(Constants.displayName) can’t read your saved layout.",
            comment: "Help for Forget Missing Items while the saved section layout can't be read"
        )
    }

    /// The ⌘-drag HUD, once per launch.
    static var hud: String {
        String(
            localized: "\(Constants.displayName) can’t save layout changes. Open Layout to see why.",
            comment: "HUD shown once per launch when a drag on the bar isn't saved because the saved layout can't be read"
        )
    }
}
