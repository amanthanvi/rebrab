//
//  SenderText.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Text a sender chose, made safe to put in the dialog.
///
/// It works on Unicode scalars and builds a `String`, never a `Character` from one: a cluster cut by dropping scalars
/// (an Indic conjunct chain, say) is not a single `Character`, and making one traps.
nonisolated enum SenderText {
    static let maximumCharacters = 80
    static let maximumPathCharacters = 120
    /// What a name may carry before it is cut, whatever its characters: scalars in all, and per visible character.
    static let maximumScalars = 320
    static let maximumScalarsPerCluster = 12
    /// The most combining marks one visible character may carry.
    static let maximumMarks = 2

    /// Quote marks and look-alikes, on top of what Unicode calls a quotation mark.
    private static let extraQuotes: Set<UInt32> = [
        0x22, 0x27, 0x60, 0xAB, 0xBB, 0x2BB, 0x2BC, 0x2EE, 0x5F4, 0x275B, 0x275C, 0x275D, 0x275E, 0x275F, 0x2760,
        0x276E, 0x276F, 0x2E42, 0x301D, 0x301E, 0x301F, 0xFF02, 0xFF07, 0xFF62, 0xFF63, 0xFE41, 0xFE42, 0xFE43, 0xFE44,
        0x300C, 0x300D, 0x300E, 0x300F, 0x2033, 0x2032,
    ]

    /// Letters and fillers that draw nothing.
    private static let blanks: Set<UInt32> = [0x2800, 0x3164, 0xFFA0, 0x115F, 0x1160, 0x17B4, 0x17B5]

    /// The text with control, format and default-ignorable characters (bidi controls, tags, joiners, line and paragraph
    /// separators), private-use and unassigned code points, blank letters and every kind of quote removed, whitespace
    /// collapsed, combining marks limited, and the length capped by visible character. Nothing the sender wrote can end the
    /// line, close the quotes it is shown in, reorder the text around it or leave an empty-looking name.
    static func display(_ raw: String, limit: Int = maximumCharacters) -> String {
        let cleaned = clean(raw)
        guard !cleaned.isEmpty else { return String(localized: "(no name)") }
        return capped(cleaned, limit: limit)
    }

    /// The cleaned text without the cut to the shown length, for a tooltip that holds the whole value.
    static func full(_ raw: String, scalarLimit: Int = maximumScalars) -> String {
        let cleaned = clean(raw, scalarLimit: scalarLimit)
        return cleaned.isEmpty ? String(localized: "(no name)") : capped(cleaned, limit: .max)
    }

    /// At most limit visible characters, each with at most `maximumScalarsPerCluster` scalars. The count is of the text
    /// as it is segmented now: dropping scalars can join neighbours into one character that is longer than any that went in.
    private static func capped(_ text: String, limit: Int) -> String {
        var result = ""
        var count = 0
        for character in text {
            if count == limit { return result + "…" }
            result.unicodeScalars.append(contentsOf: character.unicodeScalars.prefix(maximumScalarsPerCluster))
            count += 1
        }
        return result
    }

    /// An identifier shown in its own line: only letters, digits, dot, dash and underscore; anything else is `?`.
    static func identifier(_ raw: String, limit: Int = 120) -> String {
        var result = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars.prefix(limit + 1) {
            let isPlain = scalar.isASCII && (scalar.properties.isAlphabetic || (0x30 ... 0x39).contains(scalar.value) || scalar == "." || scalar == "-" || scalar == "_")
            result.append(isPlain ? scalar : "?")
        }
        let text = String(result)
        guard !text.isEmpty else { return String(localized: "(no identifier)") }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// How much of a path is read: four times the longest path macOS allows, so a path that long keeps its end.
    static let maximumPathScalars = 4 * Int(MAXPATHLEN)

    /// A path with the home folder written as `~`, cleaned like any other sender text (without losing its end to the cap
    /// a name gets), and cut in the middle when it is long, keeping the end: the part that says which program it is.
    static func displayPath(_ path: String, home: String = NSHomeDirectory(), limit: Int = maximumPathCharacters) -> String {
        let cleaned = cleanedPath(path, home: home)
        guard !cleaned.isEmpty else { return String(localized: "(no path)") }
        let characters = Array(cleaned)
        // `fullPath` has already capped every character, so a path that fits is shown as it is.
        guard characters.count > limit else { return cleaned }
        let tail = limit * 2 / 3
        let head = limit - tail - 1
        return capped(String(characters.prefix(head)), limit: head) + "…" + capped(String(characters.suffix(tail)), limit: tail)
    }

    /// The cleaned path in full, for a tooltip.
    static func fullPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let cleaned = cleanedPath(path, home: home)
        return cleaned.isEmpty ? String(localized: "(no path)") : cleaned
    }

    private static func cleanedPath(_ path: String, home: String) -> String {
        let abbreviated = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        let cleaned = clean(abbreviated, scalarLimit: maximumPathScalars, marksDropped: true)
        return capped(cleaned, limit: .max)
    }

    // MARK: Cleaning

    /// - Parameter marksDropped: show a question mark where something invisible or unwanted was removed, as `identifier`
    ///   does, so a path that had it doesn't read as one that didn't. A name drops it silently.
    private static func clean(_ raw: String, scalarLimit: Int = maximumScalars, marksDropped: Bool = false) -> String {
        var output = String.UnicodeScalarView()
        var total = 0
        var lastWasSpace = true
        let limited = String(String.UnicodeScalarView(raw.unicodeScalars.prefix(scalarLimit * 4)))
        for cluster in limited {
            let scalars = Array(cluster.unicodeScalars)
            if scalars.allSatisfy({ isBreakOrSpace($0) }) {
                if !lastWasSpace { output.append(" ") }
                lastWasSpace = true
                continue
            }
            var kept = keptScalars(of: scalars)
            guard !kept.isEmpty, kept.contains(where: { !isMark($0) && !isJoiner($0) }) else {
                if marksDropped, total < scalarLimit {
                    output.append("?")
                    total += 1
                    lastWasSpace = false
                }
                continue
            }
            if marksDropped, droppedAny(in: scalars) { kept.append("?") }
            if total + kept.count > scalarLimit { break }
            output.append(contentsOf: kept)
            total += kept.count
            lastWasSpace = false
        }
        var text = String(output)
        while text.hasSuffix(" ") { text.removeLast() }
        return text
    }

    /// Whether a character had a scalar that `keptScalars` would drop.
    private static func droppedAny(in scalars: [Unicode.Scalar]) -> Bool {
        let keepJoiners = isEmojiLed(scalars)
        return scalars.contains { !isBreakOrSpace($0) && isDropped($0, keepJoiners: keepJoiners) }
    }

    /// The scalars of one visible character that survive: nothing dropped, at most two marks, at most twelve in all.
    private static func keptScalars(of scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        let keepJoiners = isEmojiLed(scalars)
        var kept: [Unicode.Scalar] = []
        var marks = 0
        for scalar in scalars where !isBreakOrSpace(scalar) && !isDropped(scalar, keepJoiners: keepJoiners) {
            if isMark(scalar) {
                marks += 1
                if marks > maximumMarks { continue }
            }
            kept.append(scalar)
            if kept.count == maximumScalarsPerCluster { break }
        }
        return kept
    }

    private static func isBreakOrSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 9 || scalar.value == 10 || scalar.value == 13 || scalar.properties.generalCategory == .spaceSeparator
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    private static func isJoiner(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x200D || scalar.value == 0xFE0F
    }

    /// A cluster that starts with an emoji keeps its joiners and variation selector; any other keeps neither.
    private static func isEmojiLed(_ scalars: [Unicode.Scalar]) -> Bool {
        guard let first = scalars.first else { return false }
        return first.value > 0x7F && first.properties.isEmoji
    }

    private static func isDropped(_ scalar: Unicode.Scalar, keepJoiners: Bool) -> Bool {
        if keepJoiners, isJoiner(scalar) { return false }
        if extraQuotes.contains(scalar.value) || blanks.contains(scalar.value) { return true }
        let properties = scalar.properties
        if properties.isDefaultIgnorableCodePoint || properties.isQuotationMark { return true }
        switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned,
             .initialPunctuation, .finalPunctuation:
            return true
        default:
            return false
        }
    }
}
