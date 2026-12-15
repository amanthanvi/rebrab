//
//  TriggerPauseHostTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Trigger admission across Zen and reconnects")
struct TriggerPauseHostTests {
    private typealias Hold = TriggerHoldDescriptor
    private typealias Snapshot = TriggerHoldSnapshot

    @MainActor
    private final class Fixture {
        var sent: [Data] = []
        var registered: Set<Hold.Key> = []
        var live = true
        var now: UInt64 = 10
        let pid: pid_t = 456
        let sender = "test.module.triggers"

        func connect(zen: Bool = false) throws -> TriggerPauseHost {
            let wire = try #require(TriggerPauseWire(
                role: .triggers, incarnation: UUID(), host: .init(pid: 123, startTime: 456, pidVersion: 1), connectionID: UUID(), epoch: UUID()
            ))
            return TriggerPauseHost(
                sender: sender, pid: pid, wire: wire, zen: zen, isCurrent: { self.live },
                send: { encoder in
                    guard let data = encoder(UInt64(self.sent.count + 1)) else {
                        Issue.record("Unencodable pause message")
                        return
                    }
                    self.sent.append(data)
                },
                now: { self.now },
                release: { key, _ in self.registered.remove(key) },
                isHeld: { key, _ in self.registered.contains(key) }
            )
        }

        @discardableResult
        func synchronize(
            _ host: TriggerPauseHost, revision: UInt64 = 1, desired: [Hold], eligible: [Hold]? = nil
        ) throws -> Snapshot {
            let snapshot = try Snapshot(desired)
            let fresh = try Snapshot(eligible ?? desired)
            let pair = try #require(host.wire.encodeSync(revision: revision, desired: snapshot, eligible: fresh))
            let previous = UInt64(sent.count)
            host.receive(pair.desired)
            host.receive(pair.eligibility)
            let line = try #require(sent.last)
            let ack = try #require(host.wire.decodeSyncAck(from: line, after: previous, revision: revision, desired: snapshot))
            return ack.retained
        }

        func url(_ action: String, _ host: TriggerPauseHost, revision: UInt64 = 1) throws -> URL {
            let stamp = "trigger-epoch=\(host.wire.epoch.uuidString)&trigger-revision=\(revision)"
            return try #require(URL(string: "rebrab://\(action)&\(stamp)"))
        }

        func admit(_ url: URL, _ host: TriggerPauseHost) -> TriggerPauseHost.Admission? {
            host.admit(SettingsURIParser.parse(url).route, url: url, process: pid)
        }
    }

    private let section = Hold(key: .hiddenSection)
    private let item = Hold(key: .item("com.example:Item"), expiresAtNanoseconds: 30_000_000_000)
    private let reveal = "reveal-item?item-id=com.example:Item&hold=true"
    private let show = "reveal-section?section=hidden&hold=true"

    @Test("A legacy item spelling cannot disconnect the other rules or authorize the replacement item")
    func staleIdentifier() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        let legacy = "com.knollsoft.Rectangle:_NS:1"
        let desired = [section, Hold(key: .item(legacy))]
        try state.synchronize(host, desired: desired)
        for id in [legacy, "com.knollsoft.Rectangle:Item-0"] {
            #expect(try state.admit(state.url("reveal-item?item-id=\(id)&hold=true", host), host) == nil)
        }
        let request = try #require(try state.admit(state.url(show, host), host))
        state.registered.insert(section.key)
        host.didDispatch(request)
        let retained = try state.synchronize(host, revision: 2, desired: desired)
        #expect(retained.holds == [section])
    }

    @Test("An acknowledgment cannot add a hold, and a refused or late reveal never counts")
    func registersOnlyAuthorizedHolds() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        let held = try state.url(reveal, host)
        #expect(state.admit(held, host) == nil)
        let retained = try state.synchronize(host, desired: [section, item], eligible: [item])
        #expect(retained.holds.isEmpty)
        #expect(state.registered.isEmpty)
        #expect(try state.admit(state.url(show, host), host) == nil)
        #expect(host.admit(SettingsURIParser.parse(held).route, url: held, process: state.pid + 1) == nil)
        let request = try #require(state.admit(held, host))
        host.didDispatch(request)
        #expect(state.sent.count == 2)
        state.registered.insert(item.key)
        host.didDispatch(request)
        #expect(state.sent.count == 3)
        #expect(state.admit(held, host) == nil)
        let kept = try state.synchronize(host, revision: 2, desired: [item])
        #expect(kept.holds == [item])
        state.now = 30_000_000_000
        let expired = try state.synchronize(host, revision: 3, desired: [item])
        #expect(expired.holds.isEmpty)
        #expect(state.registered.isEmpty)
        #expect(try state.admit(state.url(reveal, host, revision: 3), host) == nil)
    }

    @Test("Zen drops existing holds, fences queued additions and restores only newly eligible keys")
    func newEpochRequired() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        try state.synchronize(host, desired: [section, item])
        let queued = try state.url(reveal, host)
        let sectionURL = try state.url(show, host)
        let request = try #require(state.admit(sectionURL, host))
        state.registered.insert(section.key)
        host.didDispatch(request)
        let before = host.wire
        host.setZen(true)
        #expect(state.registered.isEmpty)
        #expect(!host.accepts(before.epoch))
        let line = try #require(state.sent.last)
        let change = try #require(before.decodeEpoch(from: line, after: 0))
        #expect(change.zen && change.wire == host.wire)
        try state.synchronize(host, desired: [item])
        #expect(try state.admit(state.url(reveal, host), host) == nil)
        host.setZen(false)
        try state.synchronize(host, desired: [item])
        #expect(state.admit(queued, host) == nil)
        #expect(try state.admit(state.url(show, host), host) == nil)
        #expect(try state.admit(state.url(reveal, host), host) != nil)
        #expect(state.registered.isEmpty)
    }

    @Test("An old profile request never becomes manual after Zen, disconnect or a host restart")
    func profileAdmission() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        let action = "apply-profile?profile-id=\(UUID())&profile-episode=\(UUID())&requestId=\(UUID())"
        try state.synchronize(host, desired: [])
        let queued = try state.url(action, host)
        let permit = try #require(state.admit(queued, host))
        let epoch = try #require(permit.epoch)
        #expect(host.accepts(epoch))
        #expect(try state.admit(state.url("apply-profile?profile-id=\(UUID())", host), host) == nil)
        state.live = false
        #expect(!host.accepts(epoch))
        #expect(state.admit(queued, host) == nil)
        state.live = true
        host.setZen(true)
        host.setZen(false)
        try state.synchronize(host, desired: [])
        #expect(!host.accepts(epoch))
        #expect(state.admit(queued, host) == nil)
        let restarted = try state.connect()
        defer { restarted.close() }
        try state.synchronize(restarted, desired: [])
        #expect(state.admit(queued, restarted) == nil)
        #expect(try state.admit(state.url(action, restarted), restarted) != nil)
        let independent = SettingsURISender(bundleIdentifier: "other", teamIdentifier: nil, codeHash: nil)
        let route = SettingsURIParser.parse(queued).route
        let manual = try #require(ProfileSwitchAnnouncer.triggerAdmission(route, url: queued, sender: independent))
        #expect(manual.epoch == nil)
    }

    @Test("A quit restore needs a current ownership token, even when the next pick names the very same profile")
    func quitRestore() throws {
        let state = Fixture()
        let host = try state.connect()
        let system = ModuleHostTests.FakeSystem()
        let modules = ModuleHost(environment: system.environment())
        let old = ProfileSwitchAnnouncer.installEventServerForTesting(nil, host: modules)
        let delivery = ProfileSwitchAnnouncer.deliverEvent
        defer {
            host.close()
            ProfileSwitchAnnouncer.deliverEvent = delivery
            ProfileSwitchAnnouncer.restoreEventServerForTesting(old)
        }
        let work = ProfileSwitch(profileID: UUID(), profileName: "Work", previousProfileID: nil, previousProfileName: nil)
        var active: UUID? = work.profileID
        ProfileSwitchAnnouncer.configureHost(moduleHost: modules) { .init(id: active, name: nil) }
        var token: UUID?
        ProfileSwitchAnnouncer.deliverEvent = { role, event in
            if role == .triggers, case let .activeProfileChanged(_, _, _, _, owner, _) = event { token = owner }
        }
        try state.synchronize(host, desired: [])
        let restore = UUID()
        let action = "apply-profile?profile-id=\(UUID())&profile-episode=\(UUID())&requestId=\(UUID())&trigger-restore-request="
        ProfileSwitchAnnouncer.postCommittedActive(work, triggerRequestID: restore.uuidString)
        let first = try #require(token)
        let queued = try state.url(action + restore.uuidString, host)
        let before = try #require(state.admit(queued, host)?.restoreOwner)
        #expect(before.token == first)
        #expect(try state.admit(state.url(action + "invalid", host), host) == nil)
        #expect(try state.admit(state.url(action + "\(restore)&trigger-restore-request=\(restore)", host), host) == nil)
        #expect(try state.admit(state.url(action + UUID().uuidString, host), host) == nil)
        active = nil
        #expect(state.admit(queued, host) == nil)
        active = work.profileID
        ProfileSwitchAnnouncer.postCommittedActive(work, attempted: work.profileID, maintenance: true)
        let second = try #require(token)
        #expect(first != second)
        #expect(state.admit(queued, host)?.restoreOwner?.token == second)
        #expect(ProfileSwitchAnnouncer.restoreOwner(for: restore) != before)
        active = nil
        ProfileSwitchAnnouncer.postCommittedActive(nil, attempted: work.profileID, maintenance: true)
        let settings = try #require(state.admit(queued, host)?.restoreOwner)
        #expect(settings.profile == work.profileID && settings.activeID == nil)
        active = work.profileID
        ProfileSwitchAnnouncer.postCommittedActive(work)
        #expect(state.admit(queued, host) == nil)
    }

    @Test("An admitted commit from a replaced connection reports the selection without granting ownership")
    func reconnectedCommit() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        let tag = UUID().uuidString
        let url = try state.url("apply-profile?profile-id=\(UUID())&profile-episode=\(UUID())&requestId=\(tag)", host)
        try state.synchronize(host, desired: [])
        let admission = try #require(state.admit(url, host))
        let connection = host.wire.connectionID
        #expect(admission.tag(tag, for: connection) == tag)
        host.setZen(true)
        #expect(admission.tag(tag, for: host.wire.connectionID) == tag)
        #expect(admission.tag(tag, for: UUID()) == nil)
        #expect(admission.tag(tag, for: nil) == nil)
    }

    @Test("A partial or malformed replacement fences the previous revision immediately")
    func partialSync() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        try state.synchronize(host, desired: [section])
        let queued = try state.url(show, host)
        #expect(state.admit(queued, host) != nil)
        let empty = try Snapshot([])
        let pair = try #require(host.wire.encodeSync(revision: 2, desired: empty, eligible: empty))
        host.receive(pair.desired)
        #expect(state.admit(queued, host) == nil)
        host.receive(Data("{}".utf8))
        #expect(!host.accepts(host.wire.epoch))
        host.receive(pair.eligibility)
        #expect(state.sent.count == 2)
    }
}
