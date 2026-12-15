//
//  WidgetText.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// How much of a text value a widget shows. A value can be as long as the line a script printed or a page
/// began with, so the item's title is cut to what fits beside other items, and the menu, the tooltip and
/// VoiceOver to a longer bound.
enum WidgetText {
    /// 40 characters, at the item's 12 pt font about 280 points: a third of the room beside the notch on a
    /// 14-inch MacBook Pro, and more than the readings a widget usually shows ("Net 124.4 KB/s", "CPU 49%").
    static let titleLimit = 40

    /// The most a text part may take on the bar, in points: 40 ordinary characters at 12 pt fit, and
    /// wider ones (CJK, emoji) are cut short of it with "…".
    static let titleMaxWidth: CGFloat = 280

    /// Room for a whole sentence in the menu and the spoken description, the length the file reader keeps.
    static let longLimit = 200

    /// text cut after limit characters, counted as people see them (grapheme clusters, so an emoji or a
    /// letter with its accents is never split), ending with "…" when anything was cut.
    static func capped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}
