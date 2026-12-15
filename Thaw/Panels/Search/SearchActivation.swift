//
//  SearchActivation.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import ThawUI

/// What Return does to the highlighted item, by the modifier held with it.
///
/// Return clicks the item; ⌘Return right-clicks it; ⇧Return shows it in the bar and leaves it
/// unclicked. ⌥Return Option-clicks it and ⌥⌘Return Option-right-clicks it (QS-005): ⌥ rides on
/// the click's own events (ItemClickModifiers), and such a click is a real click or nothing.
nonisolated enum SearchActivation: Equatable, CaseIterable, Sendable {
    /// Shows the item if it is concealed, then clicks it with the left button.
    case click
    /// Shows the item if it is concealed, then clicks it with the right button.
    case rightClick
    /// Shows the item for the usual interval and leaves it for the user to click.
    case showOnly
    /// As click, with ⌥ on the click's events.
    case optionClick
    /// As rightClick, with ⌥ on the click's events.
    case optionRightClick

    /// The activation for Return held with modifiers, or nil when the combination means nothing.
    init?(returnKeyModifiers modifiers: Modifiers) {
        if modifiers.isEmpty {
            self = .click
        } else if modifiers == .command {
            self = .rightClick
        } else if modifiers == .shift {
            self = .showOnly
        } else if modifiers == .option {
            self = .optionClick
        } else if modifiers == [.option, .command] {
            self = .optionRightClick
        } else {
            return nil
        }
    }

    /// The modifier keys' glyphs to show beside Return, empty for the plain key.
    var modifierGlyph: String {
        switch self {
        case .click: ""
        case .rightClick: "⌘"
        case .showOnly: "⇧"
        case .optionClick: "⌥"
        case .optionRightClick: "⌥⌘"
        }
    }

    /// The modifiers held with Return for this activation, for the menu entry's key equivalent.
    var returnKeyModifiers: NSEvent.ModifierFlags {
        switch self {
        case .click: []
        case .rightClick: .command
        case .showOnly: .shift
        case .optionClick: .option
        case .optionRightClick: [.option, .command]
        }
    }

    /// The modifiers the click's events carry: ⌥ for the Option variants, none otherwise.
    var clickModifiers: ItemClickModifiers {
        switch self {
        case .optionClick, .optionRightClick: .option
        case .click, .rightClick, .showOnly: []
        }
    }

    /// The menu entry's title.
    var menuTitle: String {
        switch self {
        case .click: String(localized: "Click Item")
        case .rightClick: String(localized: "Right-Click Item")
        case .showOnly: String(localized: "Show Item Without Clicking")
        case .optionClick: String(localized: "Option-Click Item")
        case .optionRightClick: String(localized: "Option-Right-Click Item")
        }
    }

    /// The footer button's title while this is what Return would do. A plain click reads "Show Item"
    /// for an item the click has to bring into the bar first.
    func footerTitle(itemIsInTheBar: Bool) -> String {
        switch self {
        case .click:
            if itemIsInTheBar { String(localized: "Click Item") } else { String(localized: "Show Item") }
        case .rightClick: String(localized: "Right-Click")
        case .showOnly: String(localized: "Show Item")
        case .optionClick: String(localized: "Option-Click")
        case .optionRightClick: String(localized: "Option-Right-Click")
        }
    }

    /// What VoiceOver hears once the panel has handed the item over, such as "Shown Wi-Fi".
    func announcement(itemName name: String) -> String {
        switch self {
        case .click: String(localized: "Clicked \(name)", comment: "VoiceOver: the search panel clicked a menu bar item.")
        case .rightClick: String(localized: "Right-clicked \(name)", comment: "VoiceOver: the search panel right-clicked a menu bar item.")
        case .showOnly: String(localized: "Shown \(name)", comment: "VoiceOver: the search panel showed a menu bar item without clicking it.")
        case .optionClick: String(localized: "Option-clicked \(name)", comment: "VoiceOver: the search panel Option-clicked a menu bar item.")
        case .optionRightClick: String(localized: "Option-right-clicked \(name)", comment: "VoiceOver: the search panel Option-right-clicked a menu bar item.")
        }
    }

    /// What the panel says when a click with modifiers didn't get through, so a refused ⌥-click is never silent. Nil
    /// for the plain variants, which say nothing of a failure, as before.
    func failureNotice(itemName name: String) -> String? {
        switch self {
        case .optionClick:
            String(localized: "Couldn’t Option-click \(name). It wasn’t clicked without Option either.", comment: "The search panel's Option-click of a menu bar item was refused.")
        case .optionRightClick:
            String(localized: "Couldn’t Option-right-click \(name). It wasn’t clicked without Option either.", comment: "The search panel's Option-right-click of a menu bar item was refused.")
        case .click, .rightClick, .showOnly:
            nil
        }
    }

    /// The footer button's help text.
    static var returnKeyHelp: String {
        String(localized: "Return clicks the item. ⌘Return right-clicks it. ⇧Return shows it in the menu bar without clicking. ⌥Return Option-clicks it, and ⌥⌘Return Option-right-clicks it.")
    }
}
