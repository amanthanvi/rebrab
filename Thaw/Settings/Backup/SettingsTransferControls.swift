//
//  SettingsTransferControls.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import UniformTypeIdentifiers

struct SettingsTransferControls: View {
    let settings: AppSettings
    let remote: SettingsRemote?
    @Binding var working: Bool
    let refresh: @MainActor () async -> Void

    @State private var session = SettingsTransfer()
    @State private var pending: SettingsTransfer.Review?
    @State private var undoID: UUID?
    @State private var confirmsUndo = false
    @State private var message: String?
    @State private var errorMessage: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            Text("Transfer settings between Macs").font(ThawType.body.weight(.semibold))
            Text("One readable JSON file includes menu bar behavior, visibility, shared appearance, Search and saved profile layouts. Item labels can reveal meeting titles, even in locked sections. Keep the file private.")
                .font(ThawType.detail)
            omissionNotice
            ViewThatFits {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            if let message { Text(message).font(ThawType.detail) }
        }
        .sheet(item: $pending) { review in
            reviewSheet(review).interactiveDismissDisabled()
        }
        .confirmationDialog("Undo settings import?", isPresented: $confirmsUndo, titleVisibility: .visible) {
            Button("Undo Import", role: .destructive) {
                if let undoID { run(.undo(undoID)) }
            }
        } message: {
            Text("Restore the previous preferences and remove only the inactive, unchanged profiles added by this import.")
        }
        .errorAlert("Couldn’t transfer settings", message: $errorMessage)
        .onDisappear {
            guard let operation else { return }
            operation.cancel()
            self.operation = nil
            working = false
        }
    }

    private var omissionNotice: some View {
        Text("Automatic hiding, permissions, scripts, shortcuts, custom names and images, groups, module settings, network access, sync, displays and Spaces stay on this Mac.")
            .font(ThawType.detail)
            .foregroundStyle(ThawInk.supporting)
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Export Settings…") { run(.export) }.buttonStyle(.settingsGlass)
        Button("Import Settings…") {
            guard let url = ProfileSettingsPane.FileChoosers().open() else { return }
            run(.review(UUID()), selected: url)
        }
        .buttonStyle(.settingsGlass)
        if undoID != nil {
            Button("Undo Import…") { confirmsUndo = true }.buttonStyle(.settingsGlass)
        }
    }

    private func reviewSheet(_ review: SettingsTransfer.Review) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            Text("Import settings?").font(.title2.bold())
            Text("Rebrab will back up and replace your menu bar behavior, visibility, shared appearance and Search preferences. Profiles are added as inactive copies. Your current item order stays in place.")
            omissionNotice
            if review.automatic {
                Text("Automatic sharing is on. Imported profile layouts and visibility preferences may be shared at the next sync.")
            }
            if !review.names.isEmpty {
                Text("Profiles to add").font(ThawType.body.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(review.names, id: \.self) { name in Text(verbatim: name) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
            }
            Text(layoutNote(included: review.includesLayout))
                .font(ThawType.detail)
            HStack {
                Spacer()
                Button("Cancel") {
                    pending = nil
                    run(.cancel(review.id))
                }.keyboardShortcut(.cancelAction)
                Button("Import Settings", role: .destructive) {
                    pending = nil
                    run(.confirm(review.id))
                }
            }
        }
        .padding()
        .frame(width: 480)
    }

    private func layoutNote(included: Bool) -> String {
        included
            ? String(localized: "The last profile contains the source Mac’s current layout. Apply it separately in Profiles.")
            : String(localized: "This file has no current layout. To include an arrangement, save it as a profile on the source Mac before exporting.")
    }

    private func run(_ action: SettingsTransfer.Action, selected: URL? = nil) {
        guard !working else { return }
        working = true
        operation = Task {
            defer {
                if !Task.isCancelled {
                    working = false
                    operation = nil
                }
            }
            do {
                let reply = try await request(action, selected: selected)
                try Task.checkCancellation()
                try await present(reply)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            switch action {
            case .confirm, .undo:
                working = false
                await refresh()
            default: break
            }
        }
    }

    private func present(_ reply: SettingsTransfer.Reply) async throws {
        switch reply {
        case let .exported(data, includesLayout):
            try await save(data, includesLayout: includesLayout)
        case let .review(review):
            pending = review
        case let .imported(undo, partial):
            undoID = undo
            message = partial
                ? String(localized: "Import stopped after adding some profiles. Preferences stayed unchanged. Undo Import can remove those copies.")
                : String(localized: "Settings imported. Review and apply any new layouts in Profiles.")
        case .undone:
            undoID = nil
            message = String(localized: "Settings import undone.")
        case .cancelled: return
        }
    }

    private func request(_ action: SettingsTransfer.Action, selected: URL?) async throws -> SettingsTransfer.Reply {
        if case let .review(id) = action, let selected {
            let data = try await PortableSettings.open(selected)
            try Task.checkCancellation()
            if let remote {
                guard let handoff = ProfilesLink.currentHandoff else { throw TransferFailure.unavailable }
                return try await handoff.withHandoffFile(id, writing: data) {
                    try await remote.request(SettingsBackupLink.transfer, action, patience: .seconds(60))
                }
            }
            guard let app = settings.appState else { throw TransferFailure.unavailable }
            return try session.review(data, app: app)
        }
        if let remote { return try await remote.request(SettingsBackupLink.transfer, action, patience: .seconds(60)) }
        guard let app = settings.appState else { throw TransferFailure.unavailable }
        return try session.perform(action, app: app)
    }

    private func save(_ data: Data, includesLayout: Bool) async throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Rebrab Settings.json"
        panel.message = layoutNote(included: includesLayout)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try await PortableSettings.save(data, to: url)
        try Task.checkCancellation()
        message = String(localized: "Settings exported.")
    }
}
