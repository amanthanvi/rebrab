//
//  TriggerPauseHostTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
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

    @Test("Running an automation consumes one current invitation and cannot cross Zen or an EOF")
    func runAdmission() throws {
        let state = Fixture()
        let host = try state.connect()
        defer { host.close() }
        let choice = TriggerRunChoice(id: UUID(), title: "One", token: UUID())
        let replacement = TriggerRunChoice(id: choice.id, title: choice.title, token: UUID())
        let offered = try #require(host.wire.encodeControls(.choices([choice])))
        host.receive(offered)
        #expect(!host.run(choice))
        try state.synchronize(host, desired: [])
        host.receive(offered)
        #expect(host.controls.choices == [choice])
        #expect(!host.run(replacement))
        #expect(host.run(choice))
        let line = try #require(state.sent.last)
        let command = try #require(host.wire.decodeCommand(from: line, after: 0))
        #expect(command.command == .run(id: choice.id, token: choice.token))
        #expect(!host.run(choice))
        host.receive(try #require(host.wire.encodeControls(.choices([replacement]))))
        #expect(!host.run(choice))
        host.setZen(true)
        #expect(host.controls.choices.isEmpty)
        #expect(!host.run(replacement))
        host.setZen(false)
        try state.synchronize(host, desired: [])
        host.receive(offered)
        #expect(host.controls.choices.isEmpty)
        host.receive(try #require(host.wire.encodeControls(.choices([replacement]))))
        state.live = false
        #expect(!host.run(replacement))
        host.close()
        #expect(host.controls.choices.isEmpty)
    }

    @Test("An icon reading rejects blank, invalid and legacy crops and keeps only a fixed digest")
    func iconReference() throws {
        let context = try #require(CGContext(
            data: nil, width: 20, height: 16, bitsPerComponent: 8, bytesPerRow: 80,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let empty = try #require(context.makeImage())
        #expect(TriggerIconReader.fingerprint(.init(cgImage: empty, scale: 1)) == nil)
        let bounds = CGRect(x: 0, y: 0, width: 20, height: 16)
        context.setFillColor(CGColor(gray: 0.25, alpha: 1))
        context.fill(bounds)
        let glyph = try #require(context.makeImage())
        let first = try #require(TriggerIconReader.fingerprint(.init(cgImage: glyph, scale: 1)))
        #expect(first.count == 32)
        #expect(TriggerIconReader.fingerprint(.init(cgImage: glyph, scale: 1)) == first)
        #expect(TriggerIconReader.fingerprint(.init(cgImage: glyph, scale: 1, isFromEarlierBuild: true)) == nil)
        #expect(TriggerIconReader.fingerprint(.init(cgImage: glyph, scale: 2)) == nil)
        context.setFillColor(CGColor(gray: 0.75, alpha: 1))
        context.fill(bounds)
        let changed = try #require(context.makeImage())
        #expect(TriggerIconReader.fingerprint(.init(cgImage: changed, scale: 1)) != first)
    }

    @Test("A watch that is stopped while its read is running cannot publish the result")
    func imageCancellation() async {
        let (began, signal) = AsyncStream<Void>.makeStream()
        let (finish, release) = AsyncStream<Void>.makeStream()
        let (finished, didFinish) = AsyncStream<Void>.makeStream()
        let controls = TriggerControlHost { ids in
            signal.yield(())
            for await _ in finish { break }
            didFinish.yield(())
            return ids.map { _ in Data(repeating: 1, count: 32) }
        }
        var commands: [TriggerControlCommand] = []
        controls.update(.watch(token: UUID(), items: ["a"]), isCurrent: { true }, send: { commands.append($0) })
        for await _ in began { break }
        controls.clear()
        release.yield(())
        for await _ in finished { break }
        #expect(commands.isEmpty)
    }
}
