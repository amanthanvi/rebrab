//
//  ClipBrowser.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Observation

/// The tray, Settings and Quick Search share one publication. Only its owner
/// can use an ID, and Quick Search sees fresh opaque IDs instead of revisions.
@Observable
@MainActor
final class ClipBrowser {
    private(set) var owner: UUID?
    private(set) var rows = [ClipRow]()
    private(set) var publicationID = UUID()
    var drag: ClipTransfer? {
        willSet { drag?.finish(accepted: false) }
    }

    private var quickSearch = false
    private var draft = ""
    private var index = [ClipRow]()
    private var stamps = [String: UUID]()

    func show(owner: UUID, rows: [ClipRow], query: String, quickSearch: Bool = false) {
        if self.owner != owner { revoke() }
        self.owner = owner
        self.quickSearch = quickSearch
        draft = String(query.prefix(256))
        stamps.removeAll()
        index = quickSearch ? [] : rows
        self.rows = filtered(rows)
    }

    struct Edit {
        let owner: UUID
        let previous: UUID
        let replacement: UUID?
    }

    func update(_ current: [ClipRow], after edit: Edit? = nil) {
        guard let owner else { return }
        if !quickSearch {
            index = current
            rows = filtered(current)
        } else if let edit, owner == edit.owner {
            // A deliberate edit may replace a revision. Keep the same filtered
            // subset and never insert unrelated arrivals into this publication.
            var published = Set(rows.map(\.id))
            published.remove(edit.previous)
            if let replacement = edit.replacement { published.insert(replacement) }
            rows = current.filter { published.contains($0.id) }
            stamps.removeAll()
        } else {
            let live = Set(current.map(\.id))
            if rows.contains(where: { !live.contains($0.id) }) { revoke() }
        }
    }

    private func filtered(_ source: [ClipRow]) -> [ClipRow] {
        Array(source.lazy.filter { [draft] in $0.matches(draft) }.prefix(quickSearch ? 20 : 150))
    }

    func refine(owner: UUID, query: String, now: Date) {
        guard self.owner == owner, !quickSearch else { return }
        draft = String(query.prefix(256))
        index.removeAll { !$0.pinned && $0.expires <= now }
        rows = filtered(index)
    }

    func owns(_ id: UUID, owner: UUID) -> Bool {
        self.owner == owner && rows.contains { $0.id == id }
    }

    func revoke(accessLost: Bool = false) {
        drag = nil
        if quickSearch || accessLost { publicationID = UUID() }
        owner = nil
        draft = ""
        index.removeAll()
        rows.removeAll()
        stamps.removeAll()
        quickSearch = false
    }

    func close(_ owner: UUID) {
        if self.owner == owner { revoke() }
    }

    func discard(_ owner: UUID) {
        guard self.owner == owner else { return }
        quickSearch = false
        revoke()
    }

    func publish(_ owner: UUID) -> [NotchSearchResult] {
        guard self.owner == owner, quickSearch else { return [] }
        stamps.removeAll()
        return rows.map { row in
            let stamp = UUID().uuidString
            stamps[stamp] = row.id
            return NotchSearchResult(id: stamp, title: row.title, subtitle: row.searchSubtitle, systemImage: row.symbol)
        }
    }

    func row(_ stamp: String, owner: UUID) -> ClipRow? {
        guard self.owner == owner, let id = stamps[stamp] else { return nil }
        return rows.first { $0.id == id }
    }

    func consume(_ stamp: String, owner: UUID) -> ClipRow? {
        guard let row = row(stamp, owner: owner) else { return nil }
        stamps[stamp] = nil
        return row
    }
}

private extension ClipRow {
    var searchSubtitle: String {
        let format = switch kind {
        case .text: String(localized: "Text")
        case .rich: String(localized: "Rich text")
        case .image: String(localized: "Image")
        case .file: String(localized: "File")
        }
        let pin = pinned ? String(localized: "Pinned") : nil
        let source = app.map { String(localized: "Frontmost when copied: \($0)") }
        return [pin, format, source].compactMap { $0 }.joined(separator: " · ")
    }
}

@MainActor
final class ClipboardSearch: NotchClipboardSearchProvider {
    let scopeID = "clipboard"
    let scopeTitle = String(localized: "Clipboard History")
    let actionTitle = String(localized: "Copy")
    let actionHint = String(localized: "Copies the selected item without pasting it")
    private let owner = UUID()
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
    }

    var publicationID: UUID { history.browser.publicationID }

    func results(for query: String) async -> [NotchSearchResult] {
        guard !Task.isCancelled, history.available else { return [] }
        history.search(owner: owner, query: query, quickSearch: true)
        return history.browser.publish(owner)
    }

    @discardableResult
    func activate(_ result: NotchSearchResult) -> Bool {
        guard let row = history.browser.consume(result.id, owner: owner) else { return false }
        return history.copy(row.id, owner: owner)
    }

    func isPinned(_ result: NotchSearchResult) -> Bool {
        history.available && history.browser.row(result.id, owner: owner)?.pinned == true
    }

    func edit(_ result: NotchSearchResult, change: NotchClipboardEdit) -> NotchClipboardUpdate? {
        let browser = history.browser
        guard let row = browser.consume(result.id, owner: owner),
              history.edit(row.id, owner: owner, change: change == .delete ? .delete : .pin),
              history.available, browser.owner == owner else { return nil }
        let results = browser.publish(owner)
        let index = browser.rows.firstIndex { $0.digest == row.digest }
        return NotchClipboardUpdate(results: results, selection: index.map { results[$0].id })
    }

    func paste(_ stamp: String, into target: NotchPasteTarget, dismiss: @escaping @MainActor () -> Bool) async -> Bool {
        guard let revision = history.browser.consume(stamp, owner: owner)?.id else { return false }
        return await history.paste(revision, owner: owner, destination: PasteDestination(target: target, dismissSearch: dismiss))
    }

    func discardResults() {
        history.browser.discard(owner)
    }

    func scopeDidClose() {
        history.browser.close(owner)
    }
}
