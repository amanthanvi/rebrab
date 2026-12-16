//
//  SettingsTransferTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Single-file settings transfer", .serialized, .scratchDefaults)
struct SettingsTransferTests {
    @Test("The portable file carries safe preferences and layout identifiers without host or profile privileges")
    func allowlist() throws {
        try withApp { app, transfer in
            let manager = app.profileManager
            let id = try #require(manager.profiles.first?.id)
            var profile = try manager.loadProfile(id: id)
            profile.automation = ProfileAutomation(preHook: HookScript(path: "/tmp/private-script", isEnabled: true))
            profile.hotkeys = ["private-key": Data([1, 2, 3])]
            profile.menuBarLayout.itemHotkeys = profile.hotkeys
            profile.menuBarLayout.customNames = ["com.example.chat:Status": "private-name"]
            profile.menuBarLayout.savedSectionOrder = ["hidden": ["com.example.chat:Status"]]
            profile.displayConfigurations = ["private-display": .defaultConfiguration]
            try manager.replaceProfile(profile)
            app.settings.visibility.zenKeepsControls = true
            app.settings.thawBar.useThawBarOnNativeOverflow = false
            app.settings.layout.requireOptionForSpacerEdit = true
            app.appearanceManager.mirrorActiveSpace(id: 7, key: "private-space")
            app.appearanceManager.saveOverrideForActiveSpace()
            Defaults.set(["private-grant"], forKey: .settingsURIWhitelist)
            Defaults.set(Data("private-bookmark".utf8), forKey: .profileSync)
            Defaults.store.set(true, forKey: WidgetsSettings.networkAccessKey)
            let data = try exported(transfer, app: app)
            let document = try PortableSettings.read(data)
            let text = try #require(String(bytes: data, encoding: .utf8))
            for key in ["private-", "automation", "hotkeys", "spaceOverrides", "displays", "template", "wideDisplay", "minimumWidth", "profileSync", "networkAccess"] {
                #expect(!text.contains(key))
            }
            #expect(!text.contains(id.uuidString))
            #expect(document.profiles.first?.order["hidden"] == ["com.example.chat:Status"])
            #expect(document.preferences.switches[Defaults.Key.zenKeepsControls.rawValue] == true)
            #expect(document.preferences.switches[Defaults.Key.useThawBarOnNativeOverflow.rawValue] == false)
            #expect(document.preferences.switches[Defaults.Key.requireOptionForSpacerEdit.rawValue] == true)
            #expect(document.preferences.switches[Defaults.Key.automaticOverflow.rawValue] == nil)
            #expect(document.preferences.switches[Defaults.Key.makeRoomForOverflow.rawValue] == nil)
            #expect(document.preferences.revealRoom == nil && document.preferences.arrival == nil)
            #expect(throws: SettingsBackups.Failure.unreadable) { try document.preferences.validate() }
        }
    }

    @Test("Only confirming a review changes portable settings. Copies are inactive and undo preserves this Mac")
    func roundTrip() throws {
        try withApp { app, transfer in
            let manager = app.profileManager
            let original = try #require(manager.profiles.first)
            app.settings.visibility.rehideInterval = 42
            app.settings.thawBar.useThawBarOnNativeOverflow = false
            app.settings.layout.requireOptionForSpacerEdit = true
            app.appearanceManager.configuration.leftMargin = 8
            let data = try exported(transfer, app: app)
            app.settings.visibility.rehideInterval = 12
            app.settings.thawBar.useThawBarOnNativeOverflow = true
            app.settings.layout.requireOptionForSpacerEdit = false
            app.appearanceManager.configuration.leftMargin = 2
            app.appearanceManager.mirrorActiveSpace(id: 3, key: "local")
            app.appearanceManager.saveOverrideForActiveSpace()
            let spaces = app.appearanceManager.spaceOverrides
            app.settings.displaySettings.wideDisplayRule.minimumWidth = 3072
            Defaults.set(false, forKey: .settingsURIEnabled)
            let review = try review(data, transfer: transfer, app: app)
            #expect(review.names == ["Desk (2)"])
            #expect(manager.profiles == [original])
            #expect(app.settings.visibility.rehideInterval == 12)
            let store = SettingsBackups(settings: app.settings)
            #expect(try store.list().isEmpty)
            let undo = try confirm(review, transfer: transfer, app: app)
            #expect(try store.list().map(\.reason) == [.beforeImport])
            #expect(app.settings.visibility.rehideInterval == 42)
            #expect(!app.settings.thawBar.useThawBarOnNativeOverflow)
            #expect(app.settings.layout.requireOptionForSpacerEdit)
            #expect(app.appearanceManager.configuration.leftMargin == 8)
            #expect(app.appearanceManager.spaceOverrides == spaces)
            #expect(app.settings.displaySettings.wideDisplayRule.minimumWidth == 3072)
            #expect(!Defaults.bool(forKey: .settingsURIEnabled))
            #expect(Defaults.object(forKey: .profileSync) == nil)
            let copy = try #require(manager.profiles.last)
            #expect(copy.id != original.id && manager.activeProfileID == nil)
            let imported = try manager.loadProfile(id: copy.id)
            #expect(imported.automation == nil)
            #expect(imported.appearanceConfiguration.leftMargin == 8)
            #expect(imported.generalSettings.useThawBarOnNativeOverflow == false)
            #expect(imported.generalSettings.requireOptionForSpacerEdit == true)
            #expect(copy.associatedDisplayUUID == nil && copy.associatedSpaceKey == nil)
            #expect(throws: TransferFailure.changed) { try transfer.perform(.confirm(review.id), app: app) }
            _ = try transfer.perform(.undo(undo), app: app)
            #expect(manager.profiles == [original])
            #expect(app.settings.visibility.rehideInterval == 12)
            #expect(app.appearanceManager.configuration.leftMargin == 2)
            #expect(app.appearanceManager.spaceOverrides == spaces)
            #expect(try store.list().first?.reason == .beforeRestore)
            #expect(throws: TransferFailure.undoChanged) { try transfer.perform(.undo(undo), app: app) }
        }
    }

    @Test("An unreadable current layout stays out and a readable one becomes a separate, inactive profile", .barReadable)
    func currentLayout() throws {
        let world = LayoutEditorWorld()
        let app = world.appState
        app.settings.performSetup(with: app)
        let transfer = SettingsTransfer()
        #expect(try PortableSettings(app: app).currentLayout == nil)
        let item = LayoutEditorWorld.item("Calendar")
        world.seat([item], in: .hidden)
        let bytes = try exported(transfer, app: app)
        let document = try PortableSettings.read(bytes)
        let current = try #require(document.currentLayout)
        #expect(current.order["hidden"]?.contains(item.uniqueIdentifier) == true)
        let review = try review(bytes, transfer: transfer, app: app)
        #expect(review.includesLayout)
        _ = try confirm(review, transfer: transfer, app: app)
        #expect(app.profileManager.profiles.last?.name == current.name)
        #expect(app.profileManager.activeProfileID == nil)
    }

    @Test("Cancellation, stale review and failed preimage leave profiles and preferences unchanged")
    func refusal() throws {
        try withApp { app, transfer in
            app.settings.visibility.rehideInterval = 55
            let bytes = try exported(transfer, app: app)
            let cancelled = try review(bytes, transfer: transfer, app: app)
            _ = try transfer.perform(.cancel(cancelled.id), app: app)
            #expect(throws: TransferFailure.changed) { try transfer.perform(.confirm(cancelled.id), app: app) }
            let stale = try review(bytes, transfer: transfer, app: app)
            app.settings.visibility.rehideInterval = 23
            #expect(throws: TransferFailure.changed) { try transfer.perform(.confirm(stale.id), app: app) }
            let retry = try review(bytes, transfer: transfer, app: app)
            let blocked = app.profileManager.manifestURL
            SettingsBackups.$directoryOverride.withValue(blocked) {
                #expect(throws: SettingsBackups.Failure.unavailable) { try transfer.perform(.confirm(retry.id), app: app) }
            }
            #expect(app.profileManager.profiles.count == 1)
            #expect(app.settings.visibility.rehideInterval == 23)
        }
    }

    @Test("Undo refuses to discard edits after an import", arguments: [true, false])
    func laterChanges(editProfile: Bool) throws {
        try withApp { app, transfer in
            let bytes = try exported(transfer, app: app)
            let review = try review(bytes, transfer: transfer, app: app)
            let undo = try confirm(review, transfer: transfer, app: app)
            if editProfile {
                let added = try #require(app.profileManager.profiles.last)
                try app.profileManager.renameProfile(id: added.id, to: "Changed")
            } else {
                app.settings.visibility.showOnClick.toggle()
            }
            #expect(throws: TransferFailure.undoChanged) { try transfer.perform(.undo(undo), app: app) }
            #expect(app.profileManager.profiles.count == 2)
        }
    }
}

extension SettingsTransferTests {
    #if DEBUG
        @Test("An interrupted import leaves preferences alone and can remove just the copies it wrote")
        func interruptedImport() throws {
            try withApp { app, transfer in
                let manager = app.profileManager
                let first = try #require(manager.profiles.first)
                try manager.saveProfile(name: "Office", content: manager.loadProfile(id: first.id).content)
                let original = manager.profiles
                app.settings.visibility.rehideInterval = 11
                let bytes = try exported(transfer, app: app)
                app.settings.visibility.rehideInterval = 33
                let review = try review(bytes, transfer: transfer, app: app)
                let reply = try ProfileManager.$beforeImportWrite.withValue({ name in
                    if name == "Office (2)" { throw TransferFailure.unavailable }
                }, operation: {
                    try transfer.perform(.confirm(review.id), app: app)
                })
                guard case let .imported(token, true) = reply else { throw TransferFailure.unavailable }
                #expect(manager.profiles.count == original.count + 1)
                #expect(app.settings.visibility.rehideInterval == 33)
                _ = try transfer.perform(.undo(token), app: app)
                #expect(manager.profiles == original)
                #expect(app.settings.visibility.rehideInterval == 33)
            }
        }
    #endif

    @Test("A file cannot supply unrecognized settings, local display choices, scripts or invalid timing")
    func invalid() throws {
        try withApp { app, transfer in
            let bytes = try exported(transfer, app: app)
            let original = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            var escalated = original
            var fields = try #require(escalated["preferences"] as? [String: Any])
            var switches = try #require(fields["switches"] as? [String: Bool])
            switches[Defaults.Key.automaticOverflow.rawValue] = true
            fields["switches"] = switches
            escalated["preferences"] = fields
            let forbidden = try JSONSerialization.data(withJSONObject: escalated, options: .sortedKeys)
            #expect(throws: TransferFailure.invalid) { try transfer.review(forbidden, app: app) }
            for key in ["automation", "coverLookupConsent", "displays", "spaceOverrides", "credentials", "minimumWidth"] {
                var payload = original
                var preferences = try #require(payload["preferences"] as? [String: Any])
                preferences[key] = true
                payload["preferences"] = preferences
                let altered = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
                #expect(throws: TransferFailure.invalid) { try transfer.review(altered, app: app) }
            }
            var newer = original
            newer["version"] = 999
            let unsupported = try JSONSerialization.data(withJSONObject: newer, options: .sortedKeys)
            #expect(throws: TransferFailure.invalid) { try transfer.review(unsupported, app: app) }
            app.settings.visibility.rehideInterval = 3601
            #expect(throws: TransferFailure.invalid) { try transfer.perform(.export, app: app) }
            #expect(try SettingsBackups(settings: app.settings).list().isEmpty)
        }
    }

    @Test("Selected files are bounded and exclusive. The host consumes only a named private handoff")
    func handoff() async throws {
        let root = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState()
        app.settings.performSetup(with: app)
        let transfer = SettingsTransfer()
        let bytes = try exported(transfer, app: app)
        let file = root.appending(path: "Settings.json")
        try await PortableSettings.save(bytes, to: file)
        await #expect(throws: TransferFailure.destination) { try await PortableSettings.save(Data(), to: file) }
        #expect(try await PortableSettings.open(file) == bytes)
        let link = root.appending(path: "Link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        await #expect(throws: TransferFailure.invalid) { try await PortableSettings.open(link) }
        let large = root.appending(path: "Large.json")
        try Data(count: ProfileImportPolicy.maxBytes + 1).write(to: large)
        await #expect(throws: TransferFailure.invalid) { try await PortableSettings.open(large) }
        let handoff = try HandoffDirectory.create(root: root)
        defer { handoff.release() }
        let token = UUID()
        let request = try #require(SettingsLinkPayload.encode(SettingsTransfer.Action.review(token)))
        let line = SettingsLinkMessage.request(id: UUID(), name: SettingsBackupLink.transfer, payload: request).line
        #expect(line.count < 4096)
        #expect(SettingsLinkBudget.limit(.request, SettingsBackupLink.transfer, bound: SettingsLinkBudget.ceiling) == 4096)
        let reply = try await handoff.withHandoffFile(token, writing: bytes) {
            try transfer.perform(.review(token), app: app, handoff: handoff)
        }
        guard case let .review(review) = reply else {
            Issue.record("Missing review")
            return
        }
        #expect(review.names.isEmpty)
        #expect(throws: HandoffDirectory.Failure.missing) { try transfer.perform(.review(token), app: app, handoff: handoff) }
        transfer.clear()
        #expect(throws: TransferFailure.changed) { try transfer.perform(.confirm(review.id), app: app) }
    }

    private func withApp(_ test: (AppState, SettingsTransfer) throws -> Void) throws {
        let root = try ProfileTestDirectory.make(seeding: ["Desk"])
        defer { try? FileManager.default.removeItem(at: root) }
        try ProfileManager.$directoryOverride.withValue(root) {
            let app = AppState()
            app.settings.performSetup(with: app)
            app.profileManager.appState = app
            try LayoutBackups.$asked.withValue(LayoutBackups.BackupRequests()) {
                try test(app, SettingsTransfer())
            }
        }
    }

    private func exported(_ transfer: SettingsTransfer, app: AppState) throws -> Data {
        guard case let .exported(data, _) = try transfer.perform(.export, app: app) else { throw TransferFailure.unavailable }
        return data
    }

    private func review(_ data: Data, transfer: SettingsTransfer, app: AppState) throws -> SettingsTransfer.Review {
        guard case let .review(review) = try transfer.review(data, app: app) else { throw TransferFailure.unavailable }
        return review
    }

    private func confirm(_ review: SettingsTransfer.Review, transfer: SettingsTransfer, app: AppState) throws -> UUID {
        guard case let .imported(id, false) = try transfer.perform(.confirm(review.id), app: app) else { throw TransferFailure.unavailable }
        return id
    }
}
