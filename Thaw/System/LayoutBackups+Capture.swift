//
//  LayoutBackups+Capture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension LayoutBackups {
    nonisolated enum CaptureAndSaveOutcome: Sendable {
        case saved(url: URL, lease: BackupLease?)
        case unchanged(url: URL, lease: BackupLease?)
        case barUnreadable(any Error)
        case accessUnavailable(ProfileCaptureError)
        case emptyLayout
        case invalidLayout
        case skippedForTestHost
        case failed(SaveError)

        var recoverableURL: URL? {
            switch self {
            case let .saved(url, _), let .unchanged(url, _): url
            default: nil
            }
        }

        var lease: BackupLease? {
            switch self {
            case let .saved(_, lease), let .unchanged(_, lease): lease
            default: nil
            }
        }

        fileprivate init(_ outcome: BackupWriteOutcome) {
            self = switch outcome.result {
            case let .saved(url): .saved(url: url, lease: outcome.lease)
            case let .unchanged(url): .unchanged(url: url, lease: outcome.lease)
            case .invalid(.emptyLayout): .emptyLayout
            case .invalid(.invalidStructure): .invalidLayout
            case let .failed(error): .failed(error)
            }
        }
    }

    /// Whether no backup may be taken: the layout is held (#474), so a backup would hold the record made from the saved
    /// order, and could rotate a backup from before the hold out of its ring.
    @MainActor
    private static func skipsWhileLayoutHeld(_ appState: AppState) -> Bool {
        guard appState.menuBarManager.layoutHold != nil else { return false }
        DiagLog(category: "LayoutBackups").notice("No layout backup was taken: the saved layout can't be read")
        return true
    }

    @MainActor
    static func makeBefore(_ reason: LayoutBackup.Reason, appState: AppState, in folder: URL? = nil) {
        guard !skipsWhileLayoutHeld(appState) else { return }
        asked?.reasons.append(reason)
        guard let target = savingFolder(folder),
              let backup = try? preparedBackup(reason, appState: appState, places: { barPlaces(of: $0) })
        else { return }
        Task { await BackupWriter.shared.save(backup, reason: reason, in: target) }
    }

    /// Returns a verified backup and, when requested, the lease already protecting it from pruning.
    @MainActor
    static func makeBeforeWaiting(
        _ reason: LayoutBackup.Reason,
        appState: AppState,
        in folder: URL?,
        acquireLease: Bool = false,
        onCapture: ((LayoutBackup) -> Void)? = nil,
        places: @escaping Places = { barPlaces(of: $0) }
    ) async -> CaptureAndSaveOutcome {
        guard !skipsWhileLayoutHeld(appState) else { return .barUnreadable(RestoreError.layoutUnreadable) }
        asked?.reasons.append(reason)
        guard let target = savingFolder(folder) else { return .skippedForTestHost }
        do {
            let backup = try preparedBackup(reason, appState: appState, places: places)
            // A deduplicated file can have an older position table. Keep this attempt's own read for recovery.
            onCapture?(backup)
            return await CaptureAndSaveOutcome(BackupWriter.shared.save(backup, reason: reason, in: target, acquireLease: acquireLease))
        } catch ProfileCaptureError.barUnreadable(.untrusted) {
            return .accessUnavailable(.barUnreadable(.untrusted))
        } catch {
            return .barUnreadable(error)
        }
    }

    @MainActor
    private static func preparedBackup(_ reason: LayoutBackup.Reason, appState: AppState, places: Places) throws -> LayoutBackup {
        if let seed = asked?.seed { return seed }
        let captured = try capture(reason, appState: appState, places: places)
        guard reason != .beforeProfileApply || captured.drawn != nil else {
            let live = appState.itemManager.barReadability
            throw ProfileCaptureError.barUnreadable(live == .untrusted ? .untrusted : .notSteady)
        }
        return captured
    }

    nonisolated static func savingFolder(_ folder: URL?, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        folder ?? (TestHosting.isActive(environment: environment) ? nil : directory())
    }

    /// Release in the actor when Repair has finished both reporting and reading the restored bar.
    @MainActor
    static func releaseAfterRepair(_ lease: BackupLease?) {
        if let lease {
            Task { await BackupWriter.shared.release(lease) }
        }
    }
}
