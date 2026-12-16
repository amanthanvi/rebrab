//
//  ProfileSyncTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Sync between Macs", .serialized, .scratchDefaults)
struct ProfileSyncTests {
    @Test("A saved profile never shares scripts, shortcuts, custom names, associations or diagnostic settings")
    func localFieldsStayPrivate() throws {
        var profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Work"}"#.utf8))
        profile.automation = ProfileAutomation(preHook: HookScript(path: "/tmp/private-script", isEnabled: true))
        profile.hotkeys = ["private-key": Data([1, 2, 3])]
        profile.advancedSettings.enableDiagnosticLogging = true
        profile.menuBarLayout.itemHotkeys = profile.hotkeys
        profile.menuBarLayout.customNames = ["app": "private-title"]
        profile.menuBarLayout.savedSectionOrder = ["hidden": ["com.example.chat:Status"]]
        let entry = SyncProfile(profile)
        let content = try #require(String(bytes: JSONEncoder().encode(entry), encoding: .utf8))
        #expect(!content.contains("private"))
        #expect(!content.contains("automation"))
        #expect(!content.contains("Logging"))
        #expect(!content.contains(profile.id.uuidString))
        #expect(content.contains("com.example.chat:Status"))
    }

    @Test("Saved identifiers can carry a live label even in Always Hidden")
    func sharedLabels() throws {
        var profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Work"}"#.utf8))
        let identifier = "com.example.calendar:Synthetic planning meeting"
        profile.menuBarLayout.savedSectionOrder = ["alwaysHidden": [identifier]]
        profile.menuBarLayout.itemSectionMap = [identifier: "alwaysHidden"]
        let setup = try ProfileSyncSetup(settings: AppSettings(), profiles: [profile])
        let revision = try SyncRevision.next(author: UUID(), setup: setup, after: [])
        let shared = try #require(SyncRevision.read(revision.encoded()).setup.profiles.first)
        #expect(shared.order["alwaysHidden"] == [identifier])
        #expect(shared.sections?[identifier] == "alwaysHidden")
    }

    @Test("Two Macs editing offline require a choice even if one clock is ahead")
    func concurrentChanges() throws {
        let local = try ProfileSyncSetup(settings: AppSettings(), profiles: [])
        let a = UUID()
        let b = UUID()
        let original = try SyncRevision.next(author: a, setup: local, after: [])
        let first = try SyncRevision.next(author: b, setup: local, after: [original])
        let second = try SyncRevision.next(author: a, setup: local, after: [original])
        #expect(SyncRevision.current(in: [first, second]).count == 2)
        let resolved = try SyncRevision.next(author: a, setup: local, after: [first, second])
        #expect(SyncRevision.current(in: [resolved, first]) == [resolved])
    }
}

extension ProfileSyncTests {
    @Test("Two individually valid sets that exceed the merged limit preserve the previous recovery point")
    func tooManyAfterMerge() async throws {
        try await withFolder { folder, sync, local in
            let before = try local.snapshot()
            let previous = try local.saveRecovery(before).author
            Defaults.set(previous.uuidString, forKey: .profileSyncRecovery)
            sync.start()
            let id = try #require(local.manager.profiles.first?.id)
            let base = try local.manager.loadProfile(id: id)
            let profiles = (0 ..< ProfileImportPolicy.maxEntries).map { index in
                var copy = base
                copy.name = "Peer \(index)"
                return copy
            }
            let setup = try ProfileSyncSetup(settings: local.settings, profiles: profiles)
            let peer = try SyncRevision.next(author: UUID(), setup: setup, after: [])
            try SyncDirectory(folder).save(peer)
            await sync.perform(.connect(try SyncFolder(folder)))
            let review = try #require(sync.status.review)
            await sync.perform(.receive(review: review, author: peer.author))
            #expect(sync.status.state == .invalid)
            #expect(sync.status.recovery == previous)
            #expect(Defaults.string(forKey: .profileSyncRecovery) == previous.uuidString)
            #expect(try local.snapshot() == before)
        }
    }

    @Test("Restore rejected during a profile switch keeps the same recovery point for retry")
    func busyRestore() async throws {
        try await withFolder { folder, sync, local in
            let before = try local.snapshot()
            let previous = try local.saveRecovery(before).author
            Defaults.set(previous.uuidString, forKey: .profileSyncRecovery)
            sync.start()
            await sync.perform(.connect(try SyncFolder(folder)))
            await sync.perform(.automatic(true))
            local.settings.visibility.showOnHover.toggle()
            let current = try local.snapshot()
            let request = ProfileApplyRequest(attemptID: UUID(), profileID: UUID(), origin: .manual(.profilesPage))
            let (waiting, gate) = AsyncStream<Void>.makeStream()
            let task = local.manager.applyCoordinator.start(for: request) { request in
                for await _ in waiting {}
                return request.result(layout: .refused(.layoutRefused))
            }
            await sync.perform(.restore(previous))
            gate.finish()
            _ = await task.value
            #expect(sync.status.state == .busy)
            #expect(sync.status.automatic)
            #expect(sync.status.recovery == previous)
            #expect(Defaults.string(forKey: .profileSyncRecovery) == previous.uuidString)
            #expect(try local.snapshot() == current)
            let relaunched = ProfileSync(manager: local.manager, settings: local.settings)
            defer { relaunched.disconnect() }
            relaunched.start()
            #expect(relaunched.status.recovery == previous)
            await relaunched.perform(.restore(previous))
            #expect(relaunched.status.state == .restored)
            #expect(!relaunched.status.automatic)
            #expect(try local.snapshot() == before)
            let next = try #require(relaunched.status.recovery)
            #expect(next != previous)
            #expect(try local.restorePoint(next).setup == current)
        }
    }

    #if DEBUG
        @Test("An interrupted import rotates the recovery point only after a write", arguments: [true, false])
        func partialImport(firstWriteFails: Bool) async throws {
            try await withFolder { folder, sync, local in
                let before = try local.snapshot()
                let previous = try local.saveRecovery(before).author
                Defaults.set(previous.uuidString, forKey: .profileSyncRecovery)
                sync.start()
                let id = try #require(local.manager.profiles.first?.id)
                let profiles = try ["Home", "Work"].map { name in
                    var profile = try local.manager.loadProfile(id: id)
                    profile.name = name
                    return profile
                }
                let setup = try ProfileSyncSetup(settings: local.settings, profiles: profiles)
                let peer = try SyncRevision.next(author: UUID(), setup: setup, after: [])
                try SyncDirectory(folder).save(peer)
                await sync.perform(.connect(try SyncFolder(folder)))
                let review = try #require(sync.status.review)
                await ProfileManager.$beforeImportWrite.withValue({ name in
                    if firstWriteFails || name == "Work" { throw SyncFailure.invalid }
                }, operation: {
                    await sync.perform(.receive(review: review, author: peer.author))
                })
                #expect(sync.status.state == (firstWriteFails ? .offline : .partial))
                #expect(local.manager.profiles.contains { $0.name == "Home" } == !firstWriteFails)
                let fresh = try #require(sync.status.recovery)
                #expect((fresh == previous) == firstWriteFails)
                #expect(Defaults.string(forKey: .profileSyncRecovery) == fresh.uuidString)
                let relaunched = ProfileSync(manager: local.manager, settings: local.settings)
                relaunched.start()
                #expect(relaunched.status.recovery == fresh)
                #expect(try local.restorePoint(fresh).setup == before)
            }
        }
    #endif
}

extension ProfileSyncTests {
    @Test("Enrollment reads only, automatic publication is optional and disconnect forgets access")
    func enrollment() async throws {
        try await withFolder { folder, sync, local in
            sync.start()
            #expect(sync.status.state == .off)
            await sync.perform(.check)
            #expect(sync.status.review == nil)
            let shared = try SyncFolder(folder)
            await sync.perform(.connect(shared))
            #expect(sync.status.state == .review)
            #expect(!sync.status.automatic)
            #expect(try await shared.revisions().isEmpty)
            let token = try #require(sync.status.review)
            await sync.perform(.share(review: token))
            #expect(sync.status.state == .current)
            let first = try await shared.revisions()
            #expect(first.count == 1)
            await sync.perform(.automatic(true))
            local.settings.visibility.showOnClick.toggle()
            await sync.perform(.check)
            #expect(sync.status.state == .current)
            let second = try await shared.revisions()
            #expect(second.first?.sequence == 2)
            let previous = try #require(first.first)
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: previous.filename).path))
            let relaunched = ProfileSync(manager: local.manager, settings: local.settings)
            relaunched.start()
            #expect(relaunched.status.automatic)
            #expect(relaunched.status.folder == sync.status.folder)
            relaunched.disconnect()
            await sync.perform(.disconnect)
            #expect(sync.status.state == .off)
            #expect(Defaults.data(forKey: .profileSync) == nil)
        }
    }

    @Test("A changed folder or local setup invalidates the review without writing")
    func staleReview() async throws {
        try await withFolder { folder, sync, local in
            let shared = try SyncFolder(folder)
            await sync.perform(.connect(shared))
            let first = try #require(sync.status.review)
            local.settings.visibility.showOnScroll.toggle()
            await sync.perform(.share(review: first))
            #expect(sync.status.state == .changed)
            #expect(try await shared.revisions().isEmpty)
            await sync.perform(.check)
            let second = try #require(sync.status.review)
            let peer = try SyncRevision.next(author: UUID(), setup: local.snapshot(), after: [])
            try SyncDirectory(folder).save(peer)
            await sync.perform(.share(review: second))
            #expect(sync.status.state == .changed)
            #expect(try await shared.revisions() == [peer])
        }
    }

    @Test("Only an explicit choice imports profiles. It preserves identity and local scripts, and recovery works offline")
    func receiveAndRecover() async throws {
        try await withFolder { folder, sync, local in
            let id = try #require(local.manager.profiles.first?.id)
            var desk = try local.manager.loadProfile(id: id)
            desk.automation = ProfileAutomation(preHook: HookScript(path: "/tmp/keep-local", isEnabled: true))
            try local.manager.replaceProfile(desk)
            let before = try local.snapshot()
            let incoming = try remoteSetup(changing: desk, from: local)
            let peer = try SyncRevision.next(author: UUID(), setup: incoming, after: [])
            try SyncDirectory(folder).save(peer)
            await sync.perform(.connect(try SyncFolder(folder)))
            let review = try #require(sync.status.review)
            #expect(sync.status.choices.first?.additions == ["Home"])
            #expect(sync.status.choices.first?.updates == [desk.name])
            #expect(try local.snapshot() == before)
            await sync.perform(.receive(review: review, author: peer.author))
            #expect(sync.status.state == .current)
            #expect(try local.snapshot() == incoming)
            #expect(try local.manager.loadProfile(id: id).automation?.preHook?.path == "/tmp/keep-local")
            let home = try #require(local.manager.profiles.first(where: { $0.name == "Home" }))
            #expect(try local.manager.loadProfile(id: home.id).automation == nil)
            #expect(local.manager.activeProfileID == nil)
            let previous = try #require(sync.status.recovery)
            #expect(try local.restorePoint(previous).setup == before)
            sync.disconnect()
            await sync.perform(.restore(previous))
            #expect(sync.status.state == .restored)
            #expect(try local.snapshot().settings == before.settings)
            #expect(try SyncProfile(local.manager.loadProfile(id: id)) == before.profiles.first)
            #expect(local.manager.profiles.count == 2)
            #expect(sync.status.recovery != previous)
        }
    }

    @Test("A missing or unsafe recovery directory stops before editing the first profile")
    func backupRequired() async throws {
        try await withFolder { folder, sync, local in
            let before = try local.snapshot()
            let id = try #require(local.manager.profiles.first?.id)
            let incoming = try remoteSetup(changing: local.manager.loadProfile(id: id), from: local)
            let peer = try SyncRevision.next(author: UUID(), setup: incoming, after: [])
            try SyncDirectory(folder).save(peer)
            await sync.perform(.connect(try SyncFolder(folder)))
            let token = try #require(sync.status.review)
            try FileManager.default.createSymbolicLink(at: local.recovery, withDestinationURL: folder)
            await sync.perform(.receive(review: token, author: peer.author))
            #expect(sync.status.state == .backup)
            #expect(try local.snapshot() == before)
            #expect(sync.status.recovery == nil)
            #expect(try SyncDirectory(folder).latest(at: folder) == [peer])
        }
    }

    @Test("Rollback, malformed, newer and linked files are refused, never replaced")
    func unavailableOrCorrupt() async throws {
        try await withFolder { folder, sync, local in
            let peer = try SyncRevision.next(author: UUID(), setup: local.snapshot(), after: [])
            let directory = try SyncDirectory(folder)
            try directory.save(peer)
            #expect(throws: SyncFailure.changed) { try directory.save(peer) }
            await sync.perform(.connect(try SyncFolder(folder)))
            #expect(sync.status.state == .current)
            let file = folder.appending(path: peer.filename)
            try FileManager.default.removeItem(at: file)
            await sync.perform(.check)
            #expect(sync.status.state == .offline)
            let data = try peer.encoded()
            var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["version"] = 999
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            await sync.perform(.check)
            #expect(sync.status.state == .invalid)
            json["version"] = 1
            json["automation"] = ["path": "never-import"]
            let unknown = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            #expect(throws: SyncFailure.invalid) { try SyncRevision.read(unknown) }
            try FileManager.default.removeItem(at: file)
            let target = folder.appending(path: "untouched")
            try data.write(to: target)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
            #expect(throws: (any Error).self) { try directory.latest(at: folder) }
            #expect(try Data(contentsOf: target) == data)
        }
    }

    @Test("Duplicate names and personal paths refuse the whole snapshot")
    func unsafeFields() throws {
        var profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Work"}"#.utf8))
        #expect(throws: SyncFailure.duplicate) { try ProfileSyncSetup(settings: AppSettings(), profiles: [profile, profile]) }
        profile.menuBarLayout.savedSectionOrder = ["hidden": ["com.example:private/path"]]
        #expect(throws: SyncFailure.invalid) { try ProfileSyncSetup(settings: AppSettings(), profiles: [profile]) }
        profile.menuBarLayout.savedSectionOrder = [:]
        profile.generalSettings.rehideInterval = -1
        #expect(throws: SyncFailure.invalid) { try ProfileSyncSetup(settings: AppSettings(), profiles: [profile]) }
    }

    func remoteSetup(changing desk: Profile, from local: ProfileSyncLocal) throws -> ProfileSyncSetup {
        let settings = AppSettings()
        settings.visibility.showOnHover = !local.settings.visibility.showOnHover
        var replacement = desk
        replacement.generalSettings.showOnClick.toggle()
        var added = desk
        added.name = "Home"
        return try ProfileSyncSetup(settings: settings, profiles: [replacement, added])
    }

    func withFolder(_ test: (URL, ProfileSync, ProfileSyncLocal) async throws -> Void) async throws {
        let root = try ProfileTestDirectory.make(seeding: ["Desk"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manager = ProfileManager(profilesDirectory: root)
        let settings = AppSettings()
        let sync = ProfileSync(manager: manager, settings: settings)
        defer { sync.disconnect() }
        try await test(folder, sync, ProfileSyncLocal(manager: manager, settings: settings))
    }
}
