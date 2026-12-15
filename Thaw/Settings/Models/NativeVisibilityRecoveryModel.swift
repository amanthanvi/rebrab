//
//  NativeVisibilityRecoveryModel.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// The recovery screen: it lists the apps Rebrab's record says it switched off in System Settings › Menu Bar,
/// all selected, switches the selected ones back on, and lists the other switched-off apps for System Settings.
@MainActor
@Observable
final class NativeVisibilityRecoveryModel {
    /// An app switched off in System Settings that Rebrab didn't switch off: shown, never changed.
    struct Candidate: Identifiable, Equatable {
        let id: String
        let name: String
    }

    /// An app Rebrab's record says it switched off, which recovery can switch back on.
    struct Entry: Identifiable, Equatable {
        let id: String
        let name: String
        /// When Rebrab last switched it off.
        let switchedOffAt: Date?
    }

    /// A selected app that wasn't switched back on, and why.
    struct Skipped: Identifiable, Equatable {
        let id: String
        let name: String
        let reason: String
    }

    /// What one read finds.
    struct Inventory: Equatable {
        /// Every app switched off in System Settings › Menu Bar.
        var disabled: [String]
        /// Those of them Rebrab's record says it switched off, with when. Only these can be switched back on.
        var recorded: [String: Date]
    }

    /// The answer to asking for access to Control Center's app list.
    enum Access: Equatable {
        case granted
        case refused
        /// Rebrab's record holds nothing, so there is nothing of Rebrab's to restore and no reason to ask.
        case notNeeded
    }

    /// What a restore did with the apps it was given.
    struct RestoreResult: Equatable {
        /// The apps that are on now.
        var turnedOn: [String]
        /// The apps left as they were, with why.
        var skipped: [String: String] = [:]
        /// No copy of Control Center's list could be kept first, so only switch-ons were written.
        var noCopyKept = false
    }

    struct Environment {
        var conflictingApplications: () -> [String]
        var disableNativeHiding: () -> Void
        /// Asks for read and write access to the list, only when it is needed. Throws for an unreadable record.
        var requestAccess: () throws -> Access
        var inspect: () throws -> Inventory
        /// Switches the given apps back on; never switches an app off.
        var restore: (Set<String>) async throws -> RestoreResult
        var displayName: (String) -> String
        var wait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) }
        /// True for the error the records throw when one exists but can't be read.
        var isUnreadableRecord: (Error) -> Bool = { _ in false }
        /// Moves the unreadable records aside and returns where they went.
        var setAsideUnreadableRecords: () throws -> [URL] = { [] }
        /// Present only when the runtime can back up and skip recovery without changing visibility.
        var bypassRecovery: (() throws -> [URL])?
    }

    /// The apps Rebrab switched off that are still off, by name.
    private(set) var recorded: [Entry] = []
    private(set) var candidates: [Candidate] = []
    /// The recorded apps to switch back on: all of them after each read.
    var selectedBundleIDs: Set<String> = []
    /// What the last restore left as it was.
    private(set) var skipped: [Skipped] = []
    private(set) var isBusy = false
    private(set) var hasLoaded = false
    /// False when Control Center's list wasn't read: Rebrab's record was empty and no access had been given.
    private(set) var readsSystemList = true
    private(set) var errorMessage: String?
    private(set) var successMessage: String?
    /// True while Rebrab's record of the apps it hid exists but can't be read.
    /// No app list is shown until the user sets the record aside.
    private(set) var recordIsUnreadable = false
    /// Where the unreadable records went after the user set them aside.
    private(set) var setAsideLocations: [URL] = []
    @ObservationIgnored private let environment: Environment

    init(environment: Environment) {
        self.environment = environment
    }

    var recordedBundleIDs: Set<String> {
        Set(recorded.map(\.id))
    }

    var supportsRecoveryBypass: Bool {
        environment.bypassRecovery != nil
    }

    var canRestore: Bool {
        hasLoaded && !isBusy && !selectedBundleIDs.isDisjoint(with: recordedBundleIDs)
    }

    func load() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        successMessage = nil
        skipped = []
        hasLoaded = false
        defer { isBusy = false }
        do {
            for _ in 0 ..< 50 {
                if environment.conflictingApplications().isEmpty {
                    break
                }
                try await environment.wait()
            }
            try requireExclusiveAccess()
            environment.disableNativeHiding()
            try loadWithAccess()
        } catch {
            noteFailure(error)
        }
    }

    /// Sets the unreadable records aside, then lists every switched-off app for System Settings: with the
    /// record gone, nothing is Rebrab's to switch back on. Call it only after the user confirmed.
    func setAsideUnreadableRecords() {
        guard recordIsUnreadable, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        successMessage = nil
        defer { isBusy = false }
        do {
            try requireExclusiveAccess()
            setAsideLocations = try environment.setAsideUnreadableRecords()
            recordIsUnreadable = false
            try loadWithAccess()
        } catch {
            noteFailure(error)
        }
    }

    /// The view calls this only after the user confirmed that unresolved apps may stay hidden.
    func bypassRecovery() {
        guard !isBusy, let bypass = environment.bypassRecovery else { return }
        isBusy = true
        errorMessage = nil
        successMessage = nil
        defer { isBusy = false }
        do {
            try requireExclusiveAccess()
            environment.disableNativeHiding()
            setAsideLocations = try bypass()
            hasLoaded = false
            recordIsUnreadable = false
            clearLists()
            successMessage = String(localized: "Recovery was skipped. Your saved layout and positions were not changed. Quit recovery and reopen Rebrab. Native hiding remains off.")
        } catch {
            noteFailure(error)
        }
    }

    /// Switches the selected recorded apps back on and reports each one it couldn't, then reads again.
    func restore() async {
        guard canRestore else { return }
        isBusy = true
        errorMessage = nil
        successMessage = nil
        skipped = []
        defer { isBusy = false }
        do {
            try requireExclusiveAccess()
            let names = Dictionary(recorded.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let name = { (bundleID: String) in names[bundleID] ?? self.environment.displayName(bundleID) }
            let result = try await environment.restore(selectedBundleIDs.intersection(recordedBundleIDs))
            skipped = result.skipped.sorted { $0.key < $1.key }.map { Skipped(id: $0.key, name: name($0.key), reason: $0.value) }
            if result.turnedOn.isEmpty {
                errorMessage = String(localized: "No app was switched back on.")
            } else {
                let list = result.turnedOn.map(name).sorted().formatted(.list(type: .and))
                successMessage = String(localized: "Switched back on and verified: \(list). Quit recovery and check your menu bar before reopening Rebrab. Native hiding remains off.")
                    + (result.noCopyKept ? " " + String(localized: "No copy of Control Center’s app list could be kept first.") : "")
            }
            // What is left of the record stays listed, selected again.
            try loadInventory()
        } catch {
            noteFailure(error)
        }
    }

    private func loadWithAccess() throws {
        switch try environment.requestAccess() {
        case .refused:
            throw RecoveryError.accessNotGranted
        case .notNeeded:
            clearLists()
            readsSystemList = false
            hasLoaded = true
        case .granted:
            try requireExclusiveAccess()
            try loadInventory()
        }
    }

    private func loadInventory() throws {
        let inventory = try environment.inspect()
        let off = Set(inventory.disabled)
        recorded = inventory.recorded.filter { off.contains($0.key) }
            .map { Entry(id: $0.key, name: environment.displayName($0.key), switchedOffAt: $0.value) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        candidates = inventory.disabled.filter { inventory.recorded[$0] == nil }.map {
            Candidate(id: $0, name: environment.displayName($0))
        }
        selectedBundleIDs = recordedBundleIDs
        readsSystemList = true
        recordIsUnreadable = false
        hasLoaded = true
    }

    private func clearLists() {
        recorded = []
        candidates = []
        selectedBundleIDs = []
    }

    /// An unreadable record is explained by its own state, not as an error.
    private func noteFailure(_ error: Error) {
        if environment.isUnreadableRecord(error) {
            recordIsUnreadable = true
            hasLoaded = false
            clearLists()
        } else {
            errorMessage = error.localizedDescription
        }
    }

    private func requireExclusiveAccess() throws {
        guard environment.conflictingApplications().isEmpty else { throw RecoveryError.otherManagerRunning }
    }

    enum RecoveryError: LocalizedError {
        case otherManagerRunning, accessNotGranted, normalLaunch, newerRecord

        var errorDescription: String? {
            switch self {
            case .otherManagerRunning:
                String(localized: "Quit other copies of \(Constants.displayName) and Bartender before continuing. Recovery records have been kept.")
            case .accessNotGranted:
                String(localized: "Read and write access was not granted. Try again or restore the app switches in System Settings → Menu Bar.")
            case .normalLaunch:
                String(localized: "Open recovery from Troubleshooting so normal hiding can stop first.")
            case .newerRecord:
                String(localized: "The record was written by a newer version of \(Constants.displayName), so this one leaves it as it is. Open that version to restore the apps it switched off, or turn them on in System Settings → Menu Bar.")
            }
        }
    }
}
