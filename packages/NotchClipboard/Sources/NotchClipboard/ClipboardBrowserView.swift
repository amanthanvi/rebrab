//
//  ClipboardBrowserView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// A passive hover over the tray never reveals retained text. Only an
/// explicit shortcut, menu command or Show History opens a result list.
struct ClipboardBrowserView: View {
    let history: ClipboardHistory
    let tray: Bool

    @Environment(\.notchTrayInteraction) private var interaction
    @State private var keyboardUnavailable = false
    @State private var owner = UUID()
    @State private var query = ""
    @State private var selection: UUID?
    @State private var pendingPaste: Task<Void, Never>?
    @FocusState private var typing: Bool

    private var browser: ClipBrowser { history.browser }
    private var visible: Bool { history.available && browser.owner == owner }
    private var selected: ClipRow? { browser.rows.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if visible {
                header
                results
                if tray, history.restoreWarning {
                    Text("Couldn’t restore your clipboard. Check its contents before pasting again.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if tray, let error = history.error {
                    Text(verbatim: error).font(.caption).lineLimit(2).foregroundStyle(.orange)
                }
            } else if history.available {
                Button("Show History") {
                    guard !tray || interaction.claimKeyboard() else {
                        keyboardUnavailable = true
                        return
                    }
                    keyboardUnavailable = false
                    search()
                }
                if keyboardUnavailable {
                    Text("Couldn’t take keyboard focus. Click the tray to reopen it and try again.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text("Only one view can show clipboard results at a time. Opening history here clears any other results.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("To start recording, open Settings, then Notch and Clipboard History.", systemImage: "doc.on.clipboard")
            }
        }
        .onAppear {
            if tray, history.available, interaction.consumePageRequest() { search() }
        }
        .onChange(of: visible) { _, visible in
            if !visible { redact() }
        }
        .onDisappear {
            browser.close(owner)
            redact()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                TextField("Search clipboard", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused($typing)
                    .onChange(of: query) { _, _ in if visible { search() } }
                    .onSubmit { if let selected { paste(selected) } }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.downArrow) { move(1) }
                Button("Copy") {
                    if let selected { history.copy(selected.id, owner: owner) }
                }
                .disabled(selected == nil || history.isPasting)
                Button("Paste ↩") {
                    if let selected { paste(selected) }
                }
                .disabled(selected == nil || history.isPasting || history.target == nil)
                .help("Paste into the previous app, then restore the clipboard if it hasn’t changed.")
                Button("Hide") { browser.close(owner) }
            }
            Text("Use app:Mail for the frontmost app or kind:text, kind:rich, kind:image or kind:file.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var results: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if browser.rows.isEmpty {
                        Text("No matching copies").foregroundStyle(.secondary)
                    }
                    ForEach(browser.rows) { row in
                        rowView(row).id(row.id)
                    }
                }
            }
            .onChange(of: selection) { _, id in
                if let id { scroll.scrollTo(id) }
            }
            .onChange(of: browser.rows.map(\.id)) { _, ids in
                if let selection, !ids.contains(selection) { self.selection = ids.first }
            }
        }
    }

    private func rowView(_ row: ClipRow) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 26)
                .overlay { ClipDragHandle(history: history, row: row, owner: owner) }
                .help("Drag to copy")
            Button {
                selection = row.id
                typing = true
            } label: {
                HStack {
                    ClipIcon(history: history, row: row, owner: owner)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: row.title).lineLimit(1)
                        HStack(spacing: 6) {
                            Text(row.captured, style: .time)
                            if let app = row.app { Text("Frontmost: \(app)").lineLimit(1) }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selection == row.id ? .isSelected : [])
            Button { history.edit(row.id, owner: owner, change: .pin) } label: {
                Image(systemName: row.pinned ? "pin.fill" : "pin")
            }
            .accessibilityLabel(row.pinned ? Text("Unpin") : Text("Pin"))
            Button(role: .destructive) { history.edit(row.id, owner: owner, change: .delete) } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Delete item")
        }
        .buttonStyle(.borderless)
        .padding(4)
        .background(selection == row.id ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private func search() {
        if visible {
            browser.refine(owner: owner, query: query, now: history.context.now)
        } else {
            history.search(owner: owner, query: query)
        }
        guard visible else { return }
        selection = browser.rows.first?.id
        typing = true
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard visible, !browser.rows.isEmpty else { return .ignored }
        let index = browser.rows.firstIndex(where: { $0.id == selection }) ?? 0
        selection = browser.rows[min(max(index + step, 0), browser.rows.count - 1)].id
        return .handled
    }

    private func paste(_ row: ClipRow) {
        guard !history.isPasting else { return }
        pendingPaste = Task { await history.paste(row.id, owner: owner) }
    }

    private func redact() {
        pendingPaste?.cancel()
        pendingPaste = nil
        query = ""
        selection = nil
        typing = false
        keyboardUnavailable = false
    }
}

extension ClipRow {
    var title: String {
        if !preview.isEmpty { return String(preview.prefix(180)) }
        if let recognized, !recognized.isEmpty { return String(recognized.prefix(180)) }
        return kind == .image ? String(localized: "Image") : String(localized: "File")
    }

    var symbol: String {
        switch kind {
        case .text: "doc.plaintext"
        case .rich: "doc.richtext"
        case .image: "photo"
        case .file: "doc"
        }
    }
}

private struct ClipIcon: View {
    let history: ClipboardHistory
    let row: ClipRow
    let owner: UUID
    @State private var preview: CGImage?

    var body: some View {
        Group {
            if let preview {
                Image(decorative: preview, scale: 2).resizable().scaledToFit()
            } else {
                Image(systemName: row.symbol)
            }
        }
        .frame(width: 28, height: 28)
        .task(id: row.id) {
            guard row.kind == .image, history.browser.owns(row.id, owner: owner) else { return }
            let permit = history.gate.issue(), store = history.store, now = history.context.now, id = row.id
            let result = await Task.detached(priority: .utility) { () -> CGImage? in
                guard case let .image(data) = try? store.item(id, now: now, permit: permit) else { return nil }
                return ClipboardImage.preview(data, edge: 96)
            }.value
            guard !Task.isCancelled, permit.current, history.browser.owns(id, owner: owner) else { return }
            preview = result
        }
        .onDisappear { preview = nil }
    }
}
