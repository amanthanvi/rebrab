//
//  DiagnosticFilesSection+Actions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import UniformTypeIdentifiers

extension DiagnosticFilesSection {
    /// What the section's buttons reach outside the view. Tests supply their own,
    /// so no panel opens, Finder stays put and no real log is copied.
    struct Actions {
        var chooseDestination: @MainActor (_ suggestedName: String, _ type: UTType) -> URL? = { suggestedName, type in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [type]
            panel.nameFieldStringValue = suggestedName
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK else { return nil }
            return panel.url
        }

        /// Opens a folder in Finder.
        var open: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

        /// Shows a written file selected in Finder.
        var reveal: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

        var exportDiagnostics: (URL) async throws -> Void = { destination in
            try await MaintenanceTools.exportDiagnostics(
                logs: DiagnosticLogger.shared.logDirectory,
                samples: CaptureDiagnostics.sampleDirectory,
                to: destination
            )
        }

        var saveItemList: @MainActor (URL) async throws -> Void = { try MaintenanceTools.saveItemList(to: $0) }
    }

    /// Deletes a temporary dump returned over the settings link only if it is an `item-dump-*.json` inside `logDirectory`
    /// and distinct from `destination`.
    nonisolated static func shouldRemoveTemporaryItemList(
        _ file: URL,
        destination: URL,
        logDirectory: URL = DiagnosticLogger.shared.logDirectory
    ) -> Bool {
        let fileURL = file.standardizedFileURL
        let destinationURL = destination.standardizedFileURL
        let logsURL = logDirectory.standardizedFileURL
        return fileURL != destinationURL
            && DiagnosticLogger.isItemDumpFile(fileURL)
            && fileURL.deletingLastPathComponent() == logsURL
    }

    /// The section where Settings is shown. In the settings process the app writes the item list, since that
    /// reads other apps' menu bar items, and this process copies it to the place chosen in its save panel.
    @MainActor
    static func current(
        _ appState: AppState,
        remote: SettingsRemote? = .current,
        logDirectory: URL = DiagnosticLogger.shared.logDirectory
    ) -> DiagnosticFilesSection {
        guard remote != nil else { return DiagnosticFilesSection() }
        let report = appState.settings.tools.appReport
        var actions = Actions()
        actions.exportDiagnostics = { destination in
            let validSamples = CaptureDiagnostics.validatedSampleDirectory(
                report.sampleDirectory,
                requireExistingDirectory: true
            )
            try await MaintenanceTools.exportDiagnostics(
                logs: logDirectory,
                samples: validSamples,
                to: destination
            )
        }
        actions.saveItemList = { destination in
            var fileName: String?
            try await ToolsTasks.perform(.writeItemList, appState: appState, remote: remote, report: { event in
                if case let .itemListFileName(written) = event {
                    fileName = written
                }
            })
            guard let fileName else { throw CocoaError(.fileWriteUnknown) }
            let list = logDirectory.appending(path: fileName, directoryHint: .notDirectory)
            defer {
                if Self.shouldRemoveTemporaryItemList(list, destination: destination, logDirectory: logDirectory) {
                    try? FileManager.default.removeItem(at: list)
                }
            }
            try MaintenanceTools.copyConfinedItemDump(named: fileName, from: logDirectory, to: destination)
        }
        return DiagnosticFilesSection(actions: actions, appReport: report)
    }
}
