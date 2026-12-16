//
//  Bartender7Spacers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation
import ThawModuleKit

/// Older layouts place gaps inline. Portable presets also give them a section
/// and zero-based order, which counts the source items that might later be skipped.
nonisolated struct Bartender7Spacers: Equatable {
    private var byKey: [String: MenuBarSpacer] = [:]
    private var explicitEmpty = false
    private var skipped = 0
    private var adjusted = false
    private var placed: [MenuBarSpacer] = []

    /// A corrupt collection must never turn into a request to delete all existing spacers.
    var descriptors: [MenuBarSpacer]? {
        placed.isEmpty && !explicitEmpty ? nil : placed
    }

    mutating func readLegacy(_ stored: [String: Any], keys: [String]) {
        let widths = Bartender7Values.dictionary(stored["GapItemWidths"])
        let labels = Bartender7Values.dictionary(stored["GapItemLabels"])
        var unplaced = Set(widths?.keys.map { $0 } ?? []).union(labels?.keys.map { $0 } ?? [])
        explicitEmpty = widths?.isEmpty == true && unplaced.isEmpty
        var seen = Set<String>()
        for key in keys where Bartender7ItemKey.parse(key, knownBundleIDs: []) == .spacer && seen.insert(key).inserted {
            explicitEmpty = false
            unplaced.remove(key)
            guard byKey.count < MenuBarSpacer.importLimit else { continue }
            let rawWidth = widths?[key]
            let width = Self.width(rawWidth)
            let text = Bartender7Values.string(labels?[key])
            let content = text.flatMap { Self.content(kind: "text", text: $0) }
            let gap = MenuBarSpacer(id: Self.legacyID(key), width: width ?? MenuBarSpacer.defaultWidth, content: content)
            adjusted = adjusted || width != gap.width || (text != nil && content == nil)
            byKey[key] = gap
        }
        skipped += unplaced.count
        if stored["GapItemWidths"] != nil && widths == nil || stored["GapItemLabels"] != nil && labels == nil {
            skipped += 1
            explicitEmpty = false
        }
    }

    /// A gap's autosave name must survive a second import. Legacy keys have
    /// no UUID, so derive a version 8 UUID from just the namespaced key.
    private static func legacyID(_ key: String) -> UUID {
        let digest = SHA256.hash(data: Data("Rebrab.import.spacer.\(key)".utf8))
        var bytes = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        bytes.6 = (bytes.6 & 0x0F) | 0x80
        bytes.8 = (bytes.8 & 0x3F) | 0x80
        return UUID(uuid: bytes)
    }

    private struct Placement {
        let section: String
        let order: Int
        let gap: MenuBarSpacer
        let widthAdjusted: Bool

        init?(_ value: Any) {
            guard let entry = Bartender7Values.dictionary(value),
                  let rawID = Bartender7Values.string(entry["id"]), let id = UUID(uuidString: rawID),
                  let tag = Bartender7TriggerReader.taggedCase(entry["section"]), tag.fields.isEmpty,
                  Bartender7LayoutConversion.sectionKeys.contains(tag.tag),
                  let index = Bartender7Values.integer(entry["order"]), (0 ..< Bartender7Values.maxListCount).contains(index),
                  let width = Bartender7Spacers.width(entry["width"])
            else { return nil }
            var content: MenuBarSpacerContent?
            if let raw = entry["content"] {
                guard let fields = Bartender7Values.dictionary(raw),
                      let kind = Bartender7TriggerReader.taggedCase(fields["kind"]), kind.fields.isEmpty
                else { return nil }
                content = Bartender7Spacers.content(kind: kind.tag, text: Bartender7Values.string(fields["value"]))
                guard kind.tag == "none" || content != nil else { return nil }
            }
            section = tag.tag
            order = index
            gap = MenuBarSpacer(id: id, width: width, content: content)
            widthAdjusted = width != gap.width
        }
    }

    private static func width(_ value: Any?) -> CGFloat? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Bartender7Values.double(number), value > 0
        else { return nil }
        return CGFloat(value)
    }

    private static func content(kind: String, text: String?) -> MenuBarSpacerContent? {
        if kind == "divider" { return .divider }
        guard let text, text.unicodeScalars.prefix(129).count <= 128,
              ImportedTriggerDraftLimits.isName(text) else { return nil }
        switch kind {
        case "emoji", "text":
            return text.count <= MenuBarSpacerContent.maximumTextLength ? .text(text) : nil
        case "symbol", "sfSymbol":
            return text.wholeMatch(of: /[A-Za-z0-9.]+/) != nil ? .symbol(text) : nil
        default: return nil
        }
    }

    mutating func readPortable(_ value: Any?, layout: inout Bartender7Layout) {
        guard let value else { return }
        guard let records = Bartender7Values.array(value) else {
            skipped += 1
            return
        }
        explicitEmpty = records.isEmpty
        var seen = Set<UUID>()
        var placements = [Placement]()
        for record in records {
            guard placements.count < MenuBarSpacer.importLimit, let placement = Placement(record),
                  seen.insert(placement.gap.id).inserted else {
                skipped += 1
                continue
            }
            placements.append(placement)
        }
        insert(placements, section: "visible", into: &layout.shownKeys)
        insert(placements, section: "hidden", into: &layout.hiddenKeys)
        insert(placements, section: "alwaysHidden", into: &layout.alwaysHiddenKeys)
    }

    private mutating func insert(_ placements: [Placement], section: String, into keys: inout [String]) {
        let pending = placements.filter { $0.section == section }.sorted { $0.order < $1.order }
        guard !placements.isEmpty else { return }
        let ids = Set(placements.map(\.gap.id))
        // When the order table includes the same spacer, use its explicit position just once.
        keys.removeAll { key in
            guard Bartender7ItemKey.parse(key, knownBundleIDs: []) == .spacer,
                  let id = UUID(uuidString: String(key.suffix(36))) else { return false }
            return ids.contains(id)
        }
        var next = 0
        for entry in pending {
            let index = max(next, entry.order)
            guard index <= keys.count else {
                skipped += 1
                continue
            }
            let key = "special.GapItem-\(entry.gap.id.uuidString)"
            adjusted = adjusted || entry.widthAdjusted
            byKey[key] = entry.gap
            keys.insert(key, at: index)
            next = index + 1
        }
    }

    mutating func place(_ key: String) -> String? {
        guard let gap = byKey.removeValue(forKey: key) else {
            skipped += 1
            explicitEmpty = false
            return nil
        }
        placed.append(gap)
        return gap.identifier
    }

    func anchor(for key: String) -> String? {
        guard Bartender7ItemKey.parse(key, knownBundleIDs: []) == .spacer,
              let id = UUID(uuidString: String(key.suffix(36))) else { return nil }
        return placed.first { $0.id == id }?.identifier
    }

    func report(for name: String, into report: inout Bartender7ImportReport) {
        if explicitEmpty {
            report.imported(.spacers, name, note: "Applying this profile removes existing spacers.")
        } else if !placed.isEmpty {
            let note: LocalizedStringResource? = adjusted ? "Rebrab adjusted a spacer width or omitted an unsupported label." : nil
            report.imported(.spacers, .init(id: "\(name): \(placed.count) spacer(s)", caption: "\(name): \(placed.count) spacer(s)"), note: note)
        }
        let missing = skipped + byKey.count
        if missing > 0 {
            report.notImported(.spacers, .init(id: "\(name): \(missing) skipped spacer(s)", caption: "\(name): \(missing) skipped spacer(s)"), reason: .spacers)
        }
    }
}
