//
//  NativeVisibilityRecoveryModelTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
#if !RECOVERY_STANDALONE
    @testable import Thaw
#endif

@MainActor
struct NativeVisibilityRecoveryModelTests {
    private struct UnreadableRecord: Error {}

    @MainActor
    private final class Harness {
        var conflicts: [String] = []
        var access = NativeVisibilityRecoveryModel.Access.granted
        var nativeDisabled = false
        var inspected = false
        var restored: Set<String>?
        var failsRestore = false
        var restoreError: Error?
        /// What the restore says it left as it was.
        var restoreSkips: [String: String] = [:]
        /// Whether the restore says it couldn't keep a copy of the list first.
        var noCopyKept = false
        var disabled = ["com.example.recorded", "com.example.manual"]
        var recorded: Set<String> = ["com.example.recorded"]
        let switchedOffAt = Date(timeIntervalSince1970: 1_800_000_000)
        var recordIsUnreadable = false
        var setAsideCalls = 0
        var failsSetAside = false
        var bypassAvailable = false
        var bypassCalls = 0
        var failsBypass = false
        let bypassedRecord = URL(fileURLWithPath: "/tmp/RecoverySkipped-test/NativeAppVisibilityJournal.json")
        let movedRecord = URL(fileURLWithPath: "/tmp/NativeAppVisibilityJournal.unreadable-1.json")

        func model() -> NativeVisibilityRecoveryModel {
            NativeVisibilityRecoveryModel(environment: .init(
                conflictingApplications: { self.conflicts },
                disableNativeHiding: { self.nativeDisabled = true },
                requestAccess: {
                    if self.recordIsUnreadable {
                        throw UnreadableRecord()
                    }
                    return self.access
                },
                inspect: {
                    self.inspected = true
                    if self.recordIsUnreadable {
                        throw UnreadableRecord()
                    }
                    return .init(
                        disabled: self.disabled,
                        recorded: Dictionary(uniqueKeysWithValues: self.recorded.map { ($0, self.switchedOffAt) })
                    )
                },
                restore: {
                    if let error = self.restoreError {
                        throw error
                    }
                    self.restored = $0
                    if self.failsRestore {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    let turnedOn = $0.subtracting(self.restoreSkips.keys)
                    self.recorded.subtract(turnedOn)
                    self.disabled.removeAll { turnedOn.contains($0) }
                    return .init(turnedOn: turnedOn.sorted(), skipped: self.restoreSkips, noCopyKept: self.noCopyKept)
                },
                displayName: { $0 },
                wait: {},
                isUnreadableRecord: { $0 is UnreadableRecord },
                setAsideUnreadableRecords: {
                    self.setAsideCalls += 1
                    if self.failsSetAside {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    self.recordIsUnreadable = false
                    self.recorded = []
                    return [self.movedRecord]
                },
                bypassRecovery: bypassAvailable ? {
                    self.bypassCalls += 1
                    if self.failsBypass {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    self.recordIsUnreadable = false
                    self.recorded = []
                    return [self.bypassedRecord]
                } : nil
            ))
        }
    }

    @Test("Rebrab's own entries are listed with their dates, all selected; the others are only shown")
    func recordedEntriesAreSelected() async {
        let harness = Harness()
        let model = harness.model()
        await model.load()
        #expect(harness.nativeDisabled)
        #expect(model.recorded == [.init(id: "com.example.recorded", name: "com.example.recorded", switchedOffAt: harness.switchedOffAt)])
        #expect(model.selectedBundleIDs == ["com.example.recorded"])
        #expect(model.candidates.map(\.id) == ["com.example.manual"])
        #expect(harness.restored == nil, "nothing is written before the user confirms")
        model.selectedBundleIDs.insert("com.example.manual")
        await model.restore()
        #expect(harness.restored == ["com.example.recorded"], "an app Rebrab didn't switch off is never switched on")
        #expect(model.successMessage != nil)
        #expect(model.recorded.isEmpty)
        #expect(!model.canRestore)
    }

    @Test("Only the selected entries are replayed")
    func onlyTheSelectedAreReplayed() async {
        let harness = Harness()
        harness.recorded = ["com.example.a", "com.example.b", "com.example.c"]
        harness.disabled = ["com.example.a", "com.example.b", "com.example.c"]
        let model = harness.model()
        await model.load()
        #expect(model.selectedBundleIDs == ["com.example.a", "com.example.b", "com.example.c"])
        model.selectedBundleIDs.remove("com.example.b")
        await model.restore()
        #expect(harness.restored == ["com.example.a", "com.example.c"])
        #expect(model.recordedBundleIDs == ["com.example.b"], "what is left stays listed")
        #expect(model.selectedBundleIDs == ["com.example.b"])
    }

    /// Council round 4 on #33, 6: a restore that couldn't keep a copy of the list says so.
    @Test("A restore that kept no copy of the list says so beside what it switched on")
    func noCopyKeptIsSaid() async {
        let sentence = "No copy of Control Center’s app list could be kept first."
        let harness = Harness()
        harness.noCopyKept = true
        let model = harness.model()
        await model.load()
        await model.restore()
        #expect(model.successMessage?.contains("com.example.recorded") == true)
        #expect(model.successMessage?.hasSuffix(sentence) == true)

        let kept = Harness()
        let other = kept.model()
        await other.load()
        await other.restore()
        #expect(other.successMessage?.contains(sentence) == false)
    }

    @Test("A skipped entry is reported, and success isn't claimed for it")
    func skippedEntriesAreReported() async {
        let harness = Harness()
        harness.recorded = ["com.example.a", "com.example.b"]
        harness.disabled = ["com.example.a", "com.example.b"]
        harness.restoreSkips = ["com.example.b": "no longer in trackedApplications"]
        let model = harness.model()
        await model.load()
        await model.restore()
        #expect(model.skipped == [.init(id: "com.example.b", name: "com.example.b", reason: "no longer in trackedApplications")])
        #expect(model.successMessage?.contains("com.example.a") == true)
        #expect(model.successMessage?.contains("com.example.b") == false)

        harness.restoreSkips = ["com.example.b": "gone"]
        await model.restore()
        #expect(model.successMessage == nil, "nothing was switched on")
        #expect(model.errorMessage != nil)
        #expect(model.skipped.map(\.id) == ["com.example.b"])
    }

    @Test func emptyJournalHasNothingToRestore() async {
        let harness = Harness()
        harness.recorded = []
        let model = harness.model()
        await model.load()
        #expect(!model.canRestore)
        model.selectedBundleIDs = ["com.example.manual"]
        #expect(!model.canRestore)
        await model.restore()
        #expect(harness.restored == nil)
    }

    @Test("Without access and with nothing recorded, the list isn't read and nothing is asked")
    func nothingRecordedNeedsNoAccess() async {
        let harness = Harness()
        harness.access = .notNeeded
        let model = harness.model()
        await model.load()
        #expect(model.hasLoaded)
        #expect(!harness.inspected)
        #expect(!model.readsSystemList)
        #expect(model.recorded.isEmpty && model.candidates.isEmpty)
        #expect(model.errorMessage == nil)
        #expect(!model.canRestore)
    }

    @Test func noDisabledApps() async {
        let harness = Harness()
        harness.recorded = []
        harness.disabled = []
        let model = harness.model()
        await model.load()
        #expect(model.hasLoaded)
        #expect(model.candidates.isEmpty)
        #expect(!model.canRestore)
    }

    @Test func accessCancelled() async {
        let harness = Harness()
        harness.access = .refused
        let model = harness.model()
        await model.load()
        #expect(harness.nativeDisabled)
        #expect(!harness.inspected)
        #expect(model.errorMessage != nil)
        #expect(!model.hasLoaded)
    }

    @Test func conflictingAppPreventsRecovery() async {
        let harness = Harness()
        harness.conflicts = ["Rebrab"]
        let model = harness.model()
        await model.load()
        #expect(!harness.nativeDisabled)
        #expect(!harness.inspected)
        #expect(model.errorMessage != nil)
    }

    @Test func conflictAfterInspectionPreventsWrite() async {
        let harness = Harness()
        let model = harness.model()
        await model.load()
        harness.conflicts = ["Bartender"]
        await model.restore()
        #expect(harness.restored == nil)
        #expect(model.errorMessage != nil)
    }

    @Test func failedRestoreKeepsSelectionForRetry() async {
        let harness = Harness()
        harness.failsRestore = true
        let model = harness.model()
        await model.load()
        await model.restore()
        #expect(model.errorMessage != nil)
        #expect(model.successMessage == nil)
        #expect(model.selectedBundleIDs == ["com.example.recorded"])
        #expect(model.recordedBundleIDs == ["com.example.recorded"])
        #expect(model.canRestore)
    }

    @Test func unreadableRecordShowsNoAppList() async {
        let harness = Harness()
        harness.recordIsUnreadable = true
        let model = harness.model()
        await model.load()
        #expect(model.recordIsUnreadable)
        #expect(model.errorMessage == nil)
        #expect(!model.hasLoaded)
        #expect(model.candidates.isEmpty)
        #expect(!model.canRestore)
        #expect(harness.setAsideCalls == 0, "Nothing is moved before the user confirms")
    }

    @Test("Setting the record aside lists every switched-off app for System Settings, and switches none on")
    func settingAsideListsEveryDisabledAppUnselected() async {
        let harness = Harness()
        harness.recordIsUnreadable = true
        let model = harness.model()
        await model.load()
        model.setAsideUnreadableRecords()
        #expect(harness.setAsideCalls == 1)
        #expect(!model.recordIsUnreadable)
        #expect(model.setAsideLocations == [harness.movedRecord])
        #expect(model.hasLoaded)
        #expect(model.recordedBundleIDs.isEmpty)
        #expect(model.candidates.map(\.id) == ["com.example.recorded", "com.example.manual"])
        #expect(model.selectedBundleIDs.isEmpty)
        #expect(!model.canRestore)
        model.selectedBundleIDs = ["com.example.manual"]
        await model.restore()
        #expect(harness.restored == nil)
    }

    @Test func setAsideDoesNothingWhileTheRecordIsReadable() async {
        let harness = Harness()
        let model = harness.model()
        await model.load()
        model.setAsideUnreadableRecords()
        #expect(harness.setAsideCalls == 0)
        #expect(model.setAsideLocations.isEmpty)
    }

    @Test func failedSetAsideKeepsTheExplanation() async {
        let harness = Harness()
        harness.recordIsUnreadable = true
        harness.failsSetAside = true
        let model = harness.model()
        await model.load()
        model.setAsideUnreadableRecords()
        #expect(model.recordIsUnreadable)
        #expect(model.errorMessage != nil)
        #expect(!model.hasLoaded)
    }

    @Test func setAsideWaitsForOtherCopiesToQuit() async {
        let harness = Harness()
        harness.recordIsUnreadable = true
        let model = harness.model()
        await model.load()
        harness.conflicts = ["Rebrab"]
        model.setAsideUnreadableRecords()
        #expect(harness.setAsideCalls == 0)
        #expect(model.recordIsUnreadable)
        #expect(model.errorMessage != nil)
    }

    @Test func recordTurningUnreadableBeforeRestoreHidesTheList() async {
        let harness = Harness()
        let model = harness.model()
        await model.load()
        #expect(model.canRestore)
        harness.recordIsUnreadable = true
        harness.restoreError = UnreadableRecord()
        await model.restore()
        #expect(model.recordIsUnreadable)
        #expect(!model.hasLoaded)
        #expect(model.candidates.isEmpty)
        #expect(model.errorMessage == nil)
    }

    @Test func olderRuntimesDoNotOfferBypass() async {
        let harness = Harness()
        let model = harness.model()
        await model.load()
        #expect(!model.supportsRecoveryBypass)
        model.bypassRecovery()
        #expect(harness.bypassCalls == 0)
        #expect(model.recordedBundleIDs == ["com.example.recorded"])
    }

    @Test func confirmedBypassKeepsBackupsAndLeavesNativeOff() async {
        let harness = Harness()
        harness.bypassAvailable = true
        let model = harness.model()
        await model.load()
        #expect(model.supportsRecoveryBypass)
        #expect(harness.bypassCalls == 0)
        model.selectedBundleIDs = ["com.example.manual"]

        model.bypassRecovery()

        #expect(harness.bypassCalls == 1)
        #expect(harness.nativeDisabled)
        #expect(harness.restored == nil)
        #expect(model.setAsideLocations == [harness.bypassedRecord])
        #expect(model.recordedBundleIDs.isEmpty)
        #expect(model.selectedBundleIDs.isEmpty)
        #expect(model.candidates.isEmpty)
        #expect(!model.hasLoaded)
        #expect(!model.canRestore)
        #expect(model.successMessage != nil)
    }

    @Test func bypassDoesNotRequireControlCenterAccess() async {
        let harness = Harness()
        harness.bypassAvailable = true
        harness.access = .refused
        let model = harness.model()
        await model.load()
        #expect(model.errorMessage != nil)

        model.bypassRecovery()

        #expect(harness.bypassCalls == 1)
        #expect(!harness.inspected)
        #expect(model.successMessage != nil)
        #expect(model.errorMessage == nil)
    }

    @Test func bypassAlsoWorksWhenTheRecordIsUnreadable() async {
        let harness = Harness()
        harness.bypassAvailable = true
        harness.recordIsUnreadable = true
        let model = harness.model()
        await model.load()
        #expect(model.recordIsUnreadable)

        model.bypassRecovery()

        #expect(!model.recordIsUnreadable)
        #expect(model.successMessage != nil)
        #expect(model.setAsideLocations == [harness.bypassedRecord])
    }

    @Test func failedBypassPreservesTheRecoveryChoices() async {
        let harness = Harness()
        harness.bypassAvailable = true
        harness.failsBypass = true
        let model = harness.model()
        await model.load()
        model.selectedBundleIDs = []

        model.bypassRecovery()

        #expect(model.errorMessage != nil)
        #expect(model.successMessage == nil)
        #expect(model.recordedBundleIDs == ["com.example.recorded"])
        #expect(model.selectedBundleIDs.isEmpty)
        #expect(!model.canRestore, "an emptied selection stays empty")
        #expect(model.setAsideLocations.isEmpty)
    }

    @Test func bypassWaitsForOtherHidingManagersToQuit() async {
        let harness = Harness()
        harness.bypassAvailable = true
        let model = harness.model()
        await model.load()
        harness.conflicts = ["Bartender"]

        model.bypassRecovery()

        #expect(harness.bypassCalls == 0)
        #expect(model.errorMessage != nil)
        #expect(model.successMessage == nil)
        #expect(model.recordedBundleIDs == ["com.example.recorded"])
    }
}
