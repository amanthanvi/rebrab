//
//  ItemSiblingLabels.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Synchronization

/// Distinct display labels for the items of one app that would otherwise all show the app's name (MB-SEC-029), such as
/// an app's two unnamed `Item-N` items.
///
/// A label is display only: it is kept in memory, keyed by the item's `uniqueIdentifier`, and read by
/// `MenuBarItem.displayName` (so Layout, search and the Rebrab Bar's tooltips show it) and by
/// `MenuBarItemDisplayName`, which never caches it. It is never persisted, never matched, never written, never part of a
/// key, a tag or `uniqueIdentifier`, and never orders a write: what is saved or shown later as an app's name, and the A–Z
/// sort, use `MenuBarItem.displayNameWithoutLabel`.
///
/// For each app (one process) with two or more items whose names would be the same:
/// - an item whose walk title (its own AX title, else its AX description) says something is "‹App› (‹text›)", after
///   the text is cleaned (`cleaned(_:)`: another app's AX text is untrusted). The text is left out when it is an
///   `Item-N` placeholder, a volatile-title app's live text, an identifier, or the app's name, and when two of the
///   app's items have the same text;
/// - every other item is "‹App› N". N counts the app's items by their `Item-N` keys' numbers when the bar read pairs
///   all of them with their keys (UnnamedItems, read only), so the number follows the item; otherwise by drawn order,
///   left to right, so a number can change when the items move.
nonisolated enum ItemSiblingLabels {
    /// The longest label text, in characters, before it is cut with an ellipsis.
    static let maxTextLength = 40

    private static let table = Mutex<[String: String]>([:])

    /// The item's label, if it has one now.
    static func label(for item: MenuBarItem) -> String? {
        label(forIdentifier: item.uniqueIdentifier)
    }

    static func label(forIdentifier identifier: String) -> String? {
        table.withLock { $0[identifier] }
    }

    /// Replaces the labels with those of items, reading the pairing from the last bar read if there is one.
    /// MenuBarItemDisplayName never caches a label, so a change shows at once everywhere.
    static func publish(_ items: [MenuBarItem], snapshot: MenuBarSnapshot?, table positions: PositionTable?) {
        let labels = labels(for: items, snapshot: snapshot, table: positions) { $0.autoDetectedName }
        table.withLock { $0 = labels }
    }

    /// The labels for items, by `uniqueIdentifier`. baseName is the name an item would show without one.
    static func labels(
        for items: [MenuBarItem],
        snapshot: MenuBarSnapshot?,
        table: PositionTable?,
        baseName: (MenuBarItem) -> String
    ) -> [String: String] {
        let candidates = items.filter(isLabelled)
        let byApp = Dictionary(grouping: candidates) { AppGroup(pid: $0.sourcePID ?? $0.ownerPID, namespace: $0.tag.namespace) }
        var result: [String: String] = [:]
        for group in byApp.values {
            let byName = Dictionary(grouping: group, by: baseName)
            for (name, siblings) in byName where siblings.count > 1 {
                for (item, label) in labels(of: siblings, name: name, snapshot: snapshot, table: table) {
                    result[item.uniqueIdentifier] = label
                }
            }
        }
        return result
    }

    /// Another app's text, safe to show: control, format (bidi overrides and isolates, zero-width marks) and separator
    /// characters dropped, line breaks and tabs turned into spaces, runs of spaces collapsed, and cut to
    /// `maxTextLength` characters with an ellipsis. Nil when nothing is left. `keepingEmojiJoins` keeps the format
    /// characters an emoji is built from (emojiJoins(in:)); any other is dropped as before.
    static func cleaned(_ text: String, keepingEmojiJoins: Bool = false) -> String? {
        let source = Array(text.unicodeScalars)
        let joins = keepingEmojiJoins ? emojiJoins(in: source) : []
        var scalars = String.UnicodeScalarView()
        for (index, scalar) in source.enumerated() {
            switch scalar.properties.generalCategory {
            case .control:
                if scalar == "\n" || scalar == "\r" || scalar == "\t" { scalars.append(" ") }
            case .format where joins.contains(index):
                scalars.append(scalar)
            case .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                continue
            case .spaceSeparator:
                scalars.append(" ")
            default:
                scalars.append(scalar)
            }
        }
        let collapsed = String(scalars).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > maxTextLength else { return collapsed }
        return String(collapsed.prefix(maxTextLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Where `source` holds the format characters of an emoji: a zero-width joiner with a non-ASCII emoji (or a
    /// presentation selector) right before it and a non-ASCII emoji right after (👩‍👧), and the tags of a well-formed
    /// tag sequence: 🏴, one or more tags U+E0020–E007E, then the cancel tag U+E007F (🏴󠁧󠁢󠁥󠁮󠁧󠁿). A stray tag, an
    /// unterminated run and any other joiner are left out, since they'd be invisible text.
    private static func emojiJoins(in source: [Unicode.Scalar]) -> Set<Int> {
        let isEmoji = { (scalar: Unicode.Scalar) in scalar.value > 0x7F && scalar.properties.isEmoji }
        var joins = Set<Int>()
        for index in source.indices {
            if source[index] == "\u{200D}", index > 0, index + 1 < source.count,
               isEmoji(source[index - 1]) || source[index - 1] == "\u{FE0F}", isEmoji(source[index + 1]) {
                joins.insert(index)
            }
            guard source[index] == "\u{1F3F4}" else { continue }
            let tags = source[(index + 1)...].prefix { (0xE0020 ... 0xE007E).contains($0.value) }
            let cancel = index + tags.count + 1
            if !tags.isEmpty, cancel < source.count, source[cancel] == "\u{E007F}" {
                joins.formUnion(index + 1 ... cancel)
            }
        }
        return joins
    }

    // MARK: Private

    private struct AppGroup: Hashable {
        var pid: pid_t
        var namespace: MenuBarItemTag.Namespace
    }

    /// Another app's items: not Rebrab's own (control items, spacers, folders), not Apple's, which have their own
    /// names.
    private static func isLabelled(_ item: MenuBarItem) -> Bool {
        guard !item.isControlItem, !item.tag.isThawOwnedNamespace, let bundleID = item.tag.namespace.bundleIdentifier else {
            return false
        }
        return !bundleID.hasPrefix("com.apple.")
    }

    private static func labels(of siblings: [MenuBarItem], name: String, snapshot: MenuBarSnapshot?, table: PositionTable?) -> [(MenuBarItem, String)] {
        let ordered = order(siblings, snapshot: snapshot, table: table)
        let texts = ordered.map { text(of: $0, name: name) }
        let counts = Dictionary(texts.compactMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
        return ordered.enumerated().map { index, item in
            if let text = texts[index], counts[text] == 1 {
                return (item, "\(name) (\(text))")
            }
            return (item, "\(name) \(index + 1)")
        }
    }

    /// The text the item shows of its own, cleaned, if it says something its app's name doesn't.
    private static func text(of item: MenuBarItem, name: String) -> String? {
        guard let title = item.title,
              !MenuBarItemTag.isGenericItemTitle(title),
              item.tag.title != MenuBarItemTag.volatileTitlePlaceholder,
              let text = cleaned(title),
              text != name,
              !looksLikeIdentifier(text)
        else { return nil }
        return text
    }

    /// A reverse-DNS or dotted identifier, or a UUID: an app's AX identifier, not a name.
    private static func looksLikeIdentifier(_ text: String) -> Bool {
        if UUID(uuidString: text) != nil { return true }
        return text.wholeMatch(of: /[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+/) != nil
    }

    /// The siblings in label order: by their paired `Item-N` keys' numbers when the read pairs every one of them, else
    /// left to right.
    private static func order(_ siblings: [MenuBarItem], snapshot: MenuBarSnapshot?, table: PositionTable?) -> [MenuBarItem] {
        let drawn = siblings.sorted { ($0.bounds.minX, $0.tag.instanceIndex) < ($1.bounds.minX, $1.tag.instanceIndex) }
        guard let snapshot, let table, let numbers = pairedNumbers(of: siblings, snapshot: snapshot, table: table) else {
            return drawn
        }
        return drawn.sorted { numbers[$0.uniqueIdentifier, default: .max] < numbers[$1.uniqueIdentifier, default: .max] }
    }

    /// Each sibling's `Item-N` number from the pairing of its app's keys with the drawn items on this read (read only:
    /// nothing is recorded), when every sibling pairs with a distinct `Item-N` key; nil otherwise.
    private static func pairedNumbers(of siblings: [MenuBarItem], snapshot: MenuBarSnapshot, table: PositionTable) -> [String: Int]? {
        guard let pid = siblings.first.map({ $0.sourcePID ?? $0.ownerPID }) else { return nil }
        let entries = snapshot.items.filter { $0.kind == .statusItem && $0.ownerPID == pid }
        let locations = Set(entries.flatMap(\.locationCandidates)).intersection(UnnamedItems.locationsNeedingMapping(in: table))
        for location in locations.sorted() {
            let mapping = UnnamedItems.mapping(at: location, snapshot: snapshot, table: table)
            guard mapping.refusal == nil, mapping.drawnCount == siblings.count else { continue }
            var numbers: [String: Int] = [:]
            for item in siblings {
                guard let entry = entries.first(where: { UnnamedItems.isSamePlace($0.frame, item.bounds) }),
                      case let .status(_, keyName)? = mapping.keys[entry.childIndex],
                      let number = itemNumber(keyName)
                else { return nil }
                numbers[item.uniqueIdentifier] = number
            }
            return Set(numbers.values).count == siblings.count ? numbers : nil
        }
        return nil
    }

    /// N of an `Item-N` key name.
    private static func itemNumber(_ name: String) -> Int? {
        guard let match = name.wholeMatch(of: /Item-(\d+)/) else { return nil }
        return Int(match.output.1)
    }
}
