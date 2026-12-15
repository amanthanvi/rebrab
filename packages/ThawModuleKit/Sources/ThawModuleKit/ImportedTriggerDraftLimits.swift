//
//  ImportedTriggerDraftLimits.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The one contract for the trigger drafts an import leaves for the Triggers module: Rebrab writes them under ``key`` and the
/// module reads them, and both sides ask the same questions, so a draft Rebrab writes is a draft the module takes.
///
/// Rebrab's import checks each draft against it before it counts as imported, and its writer checks again. The module checks
/// whatever it finds under the key as untrusted, since any process of the user's can write that key (see ``ImportedTriggerDraftsPing``).
public enum ImportedTriggerDraftLimits {
    /// The key in Rebrab's own defaults the drafts wait under. Rebrab's `Defaults.Key.importedTriggerDrafts` is the same string.
    public static let key = "ImportedTriggerDraftsV1"
    /// The most drafts one import brings in, and the most that wait under the key at once. The module reads this many at a time.
    public static let maximumDrafts = 50
    /// The most triggers the module's list may hold once drafts are added, so repeated plants can't grow it without end.
    public static let maximumTriggers = 200
    /// The most flat conditions one draft may combine.
    public static let maximumConditions = 50
    /// The most items one draft names.
    public static let maximumItems = 50
    /// The longest a name or an item identifier may be, in Unicode scalars (one letter and thousands of combining marks is thousands).
    public static let maximumTextLength = 300
    /// The longest a bundle ID may be.
    public static let maximumBundleIDLength = 255
    /// The most bytes a key may hold. A larger one is not read, and Rebrab trims what it writes to fit.
    public static let maximumBytes = 256 * 1024

    /// A bundle ID as Rebrab writes one: letters, digits, dots, hyphens and underscores, starting with a letter or a digit.
    public static func isBundleID(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard (1 ... maximumBundleIDLength).contains(scalars.count), let first = scalars.first, isASCIILetterOrDigit(first) else { return false }
        return scalars.allSatisfy { isASCIILetterOrDigit($0) || $0 == "." || $0 == "-" || $0 == "_" }
    }

    /// An item as Rebrab names one: its app's bundle ID, a colon and its title, with nothing around it and no control or
    /// direction-changing characters. The module can't put an identifier into its canonical form, only keep to the form Rebrab writes.
    public static func isItemIdentifier(_ text: String) -> Bool {
        guard isBoundedText(text), text == text.trimmingCharacters(in: .whitespacesAndNewlines), let colon = text.firstIndex(of: ":")
        else { return false }
        return isBundleID(String(text[..<colon])) && text.index(after: colon) < text.endIndex
    }

    /// A name: not blank, at most ``maximumTextLength`` scalars, with no control or direction-changing characters.
    public static func isName(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && isBoundedText(trimmed)
    }

    /// Whether a draft is well formed: a bundle ID, a name, and one to ``maximumItems`` distinct items each with an identifier and a name.
    public static func isWellFormed(appBundleID: String, appName: String, items: [(id: String, name: String)]) -> Bool {
        isBundleID(appBundleID) && isName(appName) && areValidItems(items)
    }

    static func areValidItems(_ items: [(id: String, name: String)]) -> Bool {
        (1 ... maximumItems).contains(items.count)
            && items.allSatisfy { isItemIdentifier($0.id) && isName($0.name) }
            && Set(items.map(\.id)).count == items.count
    }

    private static func isBoundedText(_ text: String) -> Bool {
        text.unicodeScalars.count <= maximumTextLength && !text.unicodeScalars.contains(where: isForbidden)
    }

    private static func isASCIILetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
    }

    /// Control characters, line and paragraph separators, and the characters that change the direction text runs in, which can make
    /// one name read as another.
    private static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return true
        default: break
        }
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A ... 0x202E, 0x2066 ... 0x2069: return true
        default: return false
        }
    }
}
