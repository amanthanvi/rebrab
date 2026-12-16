//
//  TriggerPauseWireTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("Triggers pause framing")
struct TriggerPauseWireTests {
    private typealias Wire = TriggerPauseWire
    private typealias Snapshot = TriggerHoldSnapshot
    private typealias Hold = TriggerHoldDescriptor

    private let host = HostIncarnation(pid: 71, startTime: .max, pidVersion: 99)
    private let incarnation = UUID()
    private let connection = UUID()
    private let epoch = UUID()

    private func session() throws -> Wire {
        try #require(Wire(role: .triggers, incarnation: incarnation, host: host, connectionID: connection, epoch: epoch))
    }

    private func body(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func replacing(_ data: Data, _ field: String, with value: Any?) throws -> Data {
        var object = try body(data)
        object[field] = value
        return try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    @Test("The frozen v1 ready stays opt-in, including for ordinary Triggers")
    func ready() throws {
        for role in ModuleIdentifier.allCases {
            let ready = ModuleClientEvent.ready(module: role, incarnation: incarnation)
            let old = try #require(ModuleEventFraming.encode(ready))
            #expect(try Set(body(old).keys) == ["v", "type", "module", "incarnation"])
            #expect(ModuleEventFraming.decodeClientEvent(from: old) == ready)
            #expect(Wire.decodeReady(from: old, for: role) == nil)
        }

        let new = try #require(Wire.encodeReady(for: .triggers, incarnation: incarnation))
        #expect(new.last == 0x0A)
        #expect(try Set(body(new).keys) == ["v", "type", "module", "incarnation", "pauseVersion"])
        #expect(ModuleEventFraming.decodeClientEvent(from: new) == .ready(module: .triggers, incarnation: incarnation))
        #expect(Wire.decodeReady(from: new.dropLast(), for: .triggers) == incarnation)
        let extended = try replacing(new, "futureCapability", with: true)
        #expect(Wire.decodeReady(from: extended, for: .triggers) == incarnation)
        for role in [ModuleIdentifier.scripts, .widgets] {
            #expect(Wire.encodeReady(for: role, incarnation: incarnation) == nil)
            #expect(Wire.decodeReady(from: new, for: role) == nil)
            let forged = try replacing(new, "module", with: role.rawValue)
            #expect(Wire.decodeReady(from: forged, for: .triggers) == nil)
            #expect(ModuleEventFraming.decodeClientEvent(from: forged) == .ready(module: role, incarnation: incarnation))
            #expect(Wire(role: role, incarnation: incarnation, host: host, connectionID: connection, epoch: epoch) == nil)
        }
    }

    @Test("Only unambiguous top-level ready fields can opt in to pause")
    func unambiguousReady() throws {
        let id = incarnation.uuidString
        let fields = [#""v":1"#, #""type":"ready""#, #""module":"triggers""#, #""incarnation":"\#(id)""#, #""pauseVersion":1"#]
        func frame(_ parts: [String]) -> Data {
            Data(("{ " + parts.joined(separator: ", ") + " }").utf8)
        }
        let extra = #""future:capability":{"pauseVersion":2,"data":["},\"v\":1",{"module":"widgets"}]}"#
        let extended = frame([extra] + Array(fields.reversed()))
        #expect(Wire.decodeReady(from: extended, for: .triggers) == incarnation)
        let distinct = frame(fields + [#""future-\u00e9":true"#, #""future-e\u0301":false"#])
        #expect(ModuleEventFraming.decodeClientEvent(from: distinct) == .ready(module: .triggers, incarnation: incarnation))
        #expect(Wire.decodeReady(from: distinct, for: .triggers) == incarnation)
        let repeated = frame(fields + [#""future-\u00e9":true"#, #""future-é":false"#])
        #expect(Wire.decodeReady(from: repeated, for: .triggers) == nil)
        for duplicate in [
            #""pauseVersion":2"#, #""pauseVersion":1"#, #""pause\u0056ersion":2"#,
            #""module":"widgets""#, #""incarnation":"\#(UUID().uuidString)""#, #""v":2"#, #""type":"cancelEpisode""#,
        ] {
            for parts in [[duplicate] + fields, fields + [duplicate]] {
                #expect(Wire.decodeReady(from: frame(parts), for: .triggers) == nil)
            }
        }
        for spelling in ["1.0", "1e0", "1.00000000000000000001"] {
            let ambiguous = frame(Array(fields.dropLast()) + [#""pauseVersion" : \#(spelling)"#])
            #expect(Wire.decodeReady(from: ambiguous, for: .triggers) == nil)
            #expect(ModuleEventFraming.decodeClientEvent(from: ambiguous) == .ready(module: .triggers, incarnation: incarnation))
            #expect(Wire.decodeReady(from: frame([#""v":\#(spelling)"#] + Array(fields.dropFirst())), for: .triggers) == nil)
        }
    }

    @Test("Unknown and malformed capabilities do not poison ordinary ready decoding or negotiate pause")
    func versions() throws {
        let new = try #require(Wire.encodeReady(for: .triggers, incarnation: incarnation))
        let versions: [Any?] = [nil, NSNull(), false, true, "1", -1, 0, 1.5, 2, [1]]
        for value in versions {
            let unsupported = try replacing(new, "pauseVersion", with: value)
            #expect(Wire.decodeReady(from: unsupported, for: .triggers) == nil)
            #expect(ModuleEventFraming.decodeClientEvent(from: unsupported) == .ready(module: .triggers, incarnation: incarnation))
        }
        for field in ["type", "module", "v", "incarnation"] {
            #expect(try Wire.decodeReady(from: replacing(new, field, with: nil), for: .triggers) == nil)
        }
        let cancel = try #require(ModuleEventFraming.encode(.cancelEpisode(episodeID: "rule")))
        #expect(Wire.decodeReady(from: cancel, for: .triggers) == nil)
        #expect(ModuleEventFraming.decodeClientEvent(from: cancel) == .cancelEpisode(episodeID: "rule"))
    }

    @Test("The host's start time is optional but its process identity and the ready socket remain pinned")
    func reconnect() throws {
        let missingPID = HostIncarnation(pid: 0, startTime: nil, pidVersion: 99)
        #expect(Wire(role: .triggers, incarnation: incarnation, host: missingPID, connectionID: connection, epoch: epoch) == nil)
        let peer = HostIncarnation(pid: 71, startTime: nil, pidVersion: 99)
        let old = try #require(Wire(role: .triggers, incarnation: incarnation, host: peer, connectionID: connection, epoch: epoch))
        let new = try #require(Wire(role: .triggers, incarnation: incarnation, host: peer, connectionID: UUID(), epoch: UUID()))
        let hello = try #require(new.encodeHello(sequence: 1, zen: false))
        #expect(Wire.decodeHello(from: hello, for: .triggers, incarnation: incarnation, host: peer, after: 0)?.wire == new)
        #expect(Wire.decodeHello(from: hello, for: .triggers, incarnation: incarnation, host: host, after: 0) == nil)
        let late = try #require(old.encodeInhibitAck(sequence: .max, change: 1, inhibited: false))
        #expect(new.decodeInhibitAck(from: late, after: 1, change: 1) == nil)
        let current = try #require(new.encodeInhibitAck(sequence: 2, change: 1, inhibited: false))
        #expect(new.decodeInhibitAck(from: current, after: 1, change: 1)?.inhibited == false)
        for key in ["sequence", "change", "on", "connectionID", "epoch", "hostPIDVersion"] {
            #expect(try new.decodeInhibitAck(from: replacing(current, key, with: nil), after: 1, change: 1) == nil)
        }
    }

    @Test("Only a hello for the authenticated host and this ready teaches the connection and first epoch")
    func hello() throws {
        let wire = try session()
        let hello = try #require(wire.encodeHello(sequence: 3, zen: true))
        let received = try #require(Wire.decodeHello(from: hello.dropLast(), for: .triggers, incarnation: incarnation, host: host, after: 0))
        #expect(received.wire == wire)
        #expect(received.sequence == 3 && received.zen)
        #expect(Wire.decodeHello(from: hello, for: .triggers, incarnation: incarnation, host: host, after: 3) == nil)
        #expect(Wire.decodeHello(from: hello, for: .widgets, incarnation: incarnation, host: host, after: 0) == nil)
        #expect(Wire.decodeHello(from: hello, for: .triggers, incarnation: UUID(), host: host, after: 0) == nil)
        for other in [
            HostIncarnation(pid: 72, startTime: .max, pidVersion: 99),
            HostIncarnation(pid: 71, startTime: .max, pidVersion: 100),
            HostIncarnation(pid: 71, startTime: nil, pidVersion: 99),
        ] {
            #expect(Wire.decodeHello(from: hello, for: .triggers, incarnation: incarnation, host: other, after: 0) == nil)
        }
        #expect(wire.encodeHello(sequence: 0, zen: false) == nil)
        #expect(wire.decodeEpoch(from: hello, after: 0) == nil)
    }

    @Test("An initial off and later changes require ordered acknowledgments under the latest epoch")
    func changes() throws {
        let wire = try session()
        let off = try #require(wire.encodeInhibit(change: 1, on: false))
        let initial = try #require(wire.decodeInhibit(from: off, after: 0))
        #expect(initial.change == 1 && !initial.on)
        let on = try #require(wire.encodeInhibit(change: 2, on: true))
        #expect(wire.decodeInhibit(from: on, after: 1)?.on == true)
        #expect(wire.decodeInhibit(from: on, after: 0) == nil)
        #expect(wire.decodeInhibit(from: on, after: 2) == nil)
        #expect(wire.decodeInhibit(from: off, after: .max) == nil)
        let last = try #require(wire.encodeInhibit(change: .max, on: false))
        #expect(wire.decodeInhibit(from: last, after: .max - 1)?.change == .max)
        #expect(wire.decodeInhibit(from: last, after: .max) == nil)
        #expect(wire.encodeInhibit(change: 0, on: true) == nil)
        #expect(wire.encodeEpoch(epoch, sequence: 3, zen: false) == nil)
        let next = UUID()
        let update = try #require(wire.encodeEpoch(next, sequence: 3, zen: false))
        let change = try #require(wire.decodeEpoch(from: update, after: 1))
        #expect(change.wire.epoch == next && change.sequence == 3 && !change.zen)
        #expect(wire.decodeEpoch(from: update, after: 3) == nil)
        #expect(change.wire.decodeEpoch(from: update, after: 1) == nil)
        #expect(change.wire.decodeInhibit(from: on, after: 1) == nil)
        let ack = try #require(change.wire.encodeInhibitAck(sequence: 4, change: 2, inhibited: true))
        let result = try #require(change.wire.decodeInhibitAck(from: ack, after: 3, change: 2))
        #expect(result.sequence == 4 && result.inhibited)
        #expect(wire.decodeInhibitAck(from: ack, after: 3, change: 2) == nil)
        #expect(change.wire.decodeInhibitAck(from: ack, after: 3, change: 1) == nil)
        #expect(change.wire.decodeInhibitAck(from: ack, after: 4, change: 2) == nil)
        #expect(wire.encodeInhibitAck(sequence: 1, change: 0, inhibited: false) == nil)
    }

    @Test("New messages are invisible to old dispatch and cannot cross directions or authenticated sessions")
    func isolation() throws {
        let wire = try session()
        let empty = try Snapshot([])
        let sync = try #require(wire.encodeSync(revision: 1, desired: empty, eligible: empty))
        let ack = try #require(wire.encodeSyncAck(sequence: 5, revision: 1, desired: empty, retained: empty))
        let inhibit = try #require(wire.encodeInhibit(change: 1, on: false))
        let hostLines = try [
            #require(wire.encodeHello(sequence: 1, zen: false)),
            #require(wire.encodeEpoch(UUID(), sequence: 2, zen: true)),
            #require(wire.encodeInhibitAck(sequence: 3, change: 1, inhibited: true)), ack,
        ]
        for line in hostLines + [inhibit, sync.desired, sync.eligibility] {
            #expect(line.last == 0x0A)
            #expect(ModuleEventFraming.decodeClientEvent(from: line.dropLast()) == nil)
            #expect(ModuleEventFraming.decodeHostEvent(from: line.dropLast()) == nil)
        }
        for line in hostLines {
            #expect(wire.decodeInhibit(from: line, after: 0) == nil)
            #expect(wire.decodeSync(from: line, after: 0) == nil)
        }
        for line in [inhibit, sync.desired, sync.eligibility] {
            #expect(Wire.decodeHello(from: line, for: .triggers, incarnation: incarnation, host: host, after: 0) == nil)
            #expect(wire.decodeEpoch(from: line, after: 0) == nil)
            #expect(wire.decodeInhibitAck(from: line, after: 0, change: 1) == nil)
            #expect(wire.decodeSyncAck(from: line, after: 0, revision: 1, desired: empty) == nil)
        }
        for other in try [
            #require(Wire(role: .triggers, incarnation: incarnation, host: host, connectionID: UUID(), epoch: epoch)),
            #require(Wire(role: .triggers, incarnation: UUID(), host: host, connectionID: connection, epoch: epoch)),
            #require(Wire(role: .triggers, incarnation: incarnation, host: host, connectionID: connection, epoch: UUID())),
        ] {
            #expect(other.decodeInhibit(from: inhibit, after: 0) == nil)
            #expect(other.decodeSync(from: sync.desired, after: 0) == nil)
            #expect(other.decodeSyncAck(from: ack, after: 0, revision: 1, desired: empty) == nil)
        }
    }

    @Test("Every inhibit field is required with the exact type, version and identity")
    func malformed() throws {
        let wire = try session()
        let frame = try #require(wire.encodeInhibit(change: 1, on: false))
        #expect(try replacing(frame, "change", with: 1) == frame.dropLast())
        let keys = try body(frame).keys
        #expect(Set(keys) == [
            "v", "type", "module", "pauseVersion", "incarnation", "hostPID", "hostPIDVersion",
            "hostStartTime", "connectionID", "epoch", "change", "on",
        ])
        for key in keys {
            for bad: Any? in [nil, NSNull(), ""] {
                #expect(try wire.decodeInhibit(from: replacing(frame, key, with: bad), after: 0) == nil)
            }
        }
        for (key, value): (String, Any) in [
            ("change", 0), ("change", true), ("change", -1), ("change", "1"), ("change", 1.1),
            ("on", 0), ("module", "widgets"), ("type", "pauseInhibitAck"), ("v", 2), ("pauseVersion", 2),
            ("hostPID", 72), ("hostPIDVersion", 98), ("hostStartTime", 77), ("reason", "extra"),
        ] {
            #expect(try wire.decodeInhibit(from: replacing(frame, key, with: value), after: 0) == nil)
        }
        let text = String(decoding: frame, as: UTF8.self)
        for number in ["1.0", "1e0", "1.00000000000000000001", "18446744073709551616", #"1,"change":2"#] {
            let changed = text.replacingOccurrences(of: #""change":1"#, with: #""change":"# + number)
            #expect(wire.decodeInhibit(from: Data(changed.utf8), after: 0) == nil)
        }
        for invalid in [Data(), frame + frame, frame + Data([10]), Data([0]) + frame, Data([0xFF]) + frame] {
            #expect(wire.decodeInhibit(from: invalid, after: 0) == nil)
        }
    }

    @Test("Inhibited sync can keep registrations without fresh eligibility or acknowledge an empty intersection")
    func retainedOnly() throws {
        let wire = try session()
        let desired = try Snapshot([Hold(key: .hiddenSection), Hold(key: .item("a:A"), expiresAtNanoseconds: 80)])
        let empty = try Snapshot([])
        let frames = try #require(wire.encodeSync(revision: 1, desired: desired, eligible: empty))
        let pending = try #require(wire.decodeSync(from: frames.desired, after: 0))
        let pair = try #require(pending.complete(with: frames.eligibility))
        #expect(pair.desired == desired && pair.eligible == empty)
        for retained in [empty, desired] {
            let ack = try #require(wire.encodeSyncAck(sequence: 3, revision: 1, desired: pair.desired, retained: retained))
            #expect(wire.decodeSyncAck(from: ack, after: 2, revision: 1, desired: desired)?.retained == retained)
            #expect(pending.complete(with: ack) == nil)
            for key in ["type", "sequence", "revision", "holds"] {
                #expect(try wire.decodeSyncAck(from: replacing(ack, key, with: nil), after: 2, revision: 1, desired: desired) == nil)
            }
        }
    }

    @Test("The incoming byte budget includes the LF even when the socket has already removed it")
    func lineLimit() throws {
        let ready = try #require(Wire.encodeReady(for: .triggers, incarnation: incarnation))
        let full = Data(repeating: 0x20, count: ModuleEventFraming.maxLineBytes - ready.count) + ready
        #expect(full.count == 16_384)
        #expect(Wire.decodeReady(from: full, for: .triggers) == incarnation)
        #expect(Wire.decodeReady(from: full.dropLast(), for: .triggers) == incarnation)
        let over = Data([0x20]) + full
        #expect(Wire.decodeReady(from: over, for: .triggers) == nil)
        #expect(Wire.decodeReady(from: over.dropLast(), for: .triggers) == nil)
    }

    @Test("Fresh lifetimes can be shorter than retained ones, including for the section")
    func snapshot() throws {
        let wire = try session()
        let desired = try Snapshot([Hold(key: .item("a:A")), Hold(key: .item("a:B")), Hold(key: .hiddenSection, expiresAtNanoseconds: 10)])
        let fresh = try Snapshot([Hold(key: .item("a:B")), Hold(key: .hiddenSection, expiresAtNanoseconds: 7)])
        let frames = try #require(wire.encodeSync(revision: 4, desired: desired, eligible: fresh))
        #expect(!String(decoding: frames.eligibility, as: UTF8.self).contains("a:B"))
        let pending = try #require(wire.decodeSync(from: frames.desired.dropLast(), after: 3))
        #expect(pending.revision == 4)
        let result = try #require(pending.complete(with: frames.eligibility.dropLast()))
        #expect(result.desired == desired && result.eligible == fresh)
        #expect(wire.decodeSync(from: frames.desired, after: 4) == nil)
        #expect(wire.decodeSync(from: frames.desired, after: 5) == nil)
        #expect(wire.decodeSync(from: frames.eligibility, after: 3) == nil)
        #expect(pending.complete(with: frames.desired) == nil)
        #expect(wire.encodeSync(revision: 0, desired: desired, eligible: fresh) == nil)
        let empty = try Snapshot([])
        let clear = try #require(wire.encodeSync(revision: 5, desired: empty, eligible: empty))
        let cleared = try #require(wire.decodeSync(from: clear.desired, after: 4)?.complete(with: clear.eligibility))
        #expect(cleared.desired == empty && cleared.eligible == empty)
        let retained = try Snapshot([Hold(key: .item("a:A"), expiresAtNanoseconds: 3)])
        let ack = try #require(wire.encodeSyncAck(sequence: 7, revision: 4, desired: desired, retained: retained))
        let reply = try #require(wire.decodeSyncAck(from: ack.dropLast(), after: 6, revision: 4, desired: desired))
        #expect(reply.sequence == 7 && reply.retained == retained)
        #expect(wire.decodeSyncAck(from: ack, after: 7, revision: 4, desired: desired) == nil)
        #expect(wire.decodeSyncAck(from: ack, after: 6, revision: 5, desired: desired) == nil)
        #expect(wire.decodeSyncAck(from: ack, after: 6, revision: 4, desired: empty) == nil)
        #expect(wire.encodeSyncAck(sequence: 0, revision: 4, desired: desired, retained: empty) == nil)
        #expect(wire.encodeSyncAck(sequence: 7, revision: 0, desired: desired, retained: empty) == nil)
    }

    @Test("A second line cannot change the revision, identities, count or extend a deadline")
    func invalidSubsets() throws {
        let wire = try session()
        let desired = try Snapshot([Hold(key: .hiddenSection, expiresAtNanoseconds: 8)])
        let frames = try #require(wire.encodeSync(revision: 1, desired: desired, eligible: desired))
        let pending = try #require(wire.decodeSync(from: frames.desired, after: 0))
        let fields: [(String, Any?)] = [
            ("connectionID", UUID().uuidString), ("epoch", UUID().uuidString), ("incarnation", UUID().uuidString),
            ("revision", 2), ("revision", nil), ("eligibility", nil), ("eligibility", []), ("eligibility", ["", ""]),
            ("eligibility", ["8"]), ("eligibility", ["9"]), ("eligibility", ["+1"]), ("eligibility", ["01"]),
            ("eligibility", ["18446744073709551616"]), ("eligibility", [true]),
        ]
        for (field, value) in fields {
            #expect(try pending.complete(with: replacing(frames.eligibility, field, with: value)) == nil)
        }
        for hold in [Hold(key: .hiddenSection), Hold(key: .hiddenSection, expiresAtNanoseconds: 9), Hold(key: .item("a:A"))] {
            let wrong = try Snapshot([hold])
            #expect(wire.encodeSync(revision: 1, desired: desired, eligible: wrong) == nil)
            #expect(wire.encodeSyncAck(sequence: 2, revision: 1, desired: desired, retained: wrong) == nil)
            let forged = try #require(wire.encodeSyncAck(sequence: 2, revision: 1, desired: wrong, retained: wrong))
            #expect(wire.decodeSyncAck(from: forged, after: 1, revision: 1, desired: desired) == nil)
        }
        let ack = try #require(wire.encodeSyncAck(sequence: 2, revision: 1, desired: desired, retained: desired))
        let badHolds: [Any?] = [nil, NSNull(), [["bad", "1"]], [["hidden", "1"], ["hidden", "2"]], [["a:b", "1"], ["hidden", "2"]]]
        for holds in badHolds {
            #expect(try wire.decodeSync(from: replacing(frames.desired, "holds", with: holds), after: 0) == nil)
            #expect(try wire.decodeSyncAck(from: replacing(ack, "holds", with: holds), after: 1, revision: 1, desired: desired) == nil)
        }
    }

    @Test("A full canonical array fits both ways even with maximum counters and hundreds of shorter eligible deadlines")
    func fullBudget() throws {
        let wire = try session()
        let many = (0 ..< 380).map { Hold(key: .item(":\($0)")) }
        let base = [Hold(key: .hiddenSection)] + many + [Hold(key: .item("z:/\"\\🍏"))]
        let padding = 12_288 - (try JSONEncoder().encode(Snapshot(base))).count
        let last = Hold(key: .item("z:/\"\\🍏" + String(repeating: "x", count: padding)))
        let full = try Snapshot(base.dropLast() + [last])
        #expect(try JSONEncoder().encode(full).count == 12_288)
        let earlier = try Snapshot(full.holds.map { Hold(key: $0.key, expiresAtNanoseconds: .max - 1) })
        let frames = try #require(wire.encodeSync(revision: .max, desired: full, eligible: earlier))
        let ack = try #require(wire.encodeSyncAck(sequence: .max, revision: .max, desired: full, retained: earlier))
        for line in [frames.desired, frames.eligibility, ack] {
            #expect(line.last == 0x0A && line.count <= 16_384)
        }
        #expect(frames.desired.count + frames.eligibility.count > 16_384)
        let pending = try #require(wire.decodeSync(from: frames.desired, after: .max - 1))
        let pair = try #require(pending.complete(with: frames.eligibility))
        #expect(pair.desired == full && pair.eligible == earlier)
        let result = try #require(wire.decodeSyncAck(from: ack, after: .max - 1, revision: .max, desired: full))
        #expect(result.retained == earlier && result.sequence == .max)

        // The slash costs two bytes canonically. This adds one byte without increasing raw line size.
        for line in [frames.desired, ack] {
            let oversized = Data(String(decoding: line, as: UTF8.self).replacingOccurrences(of: #"\/"#, with: "x/").utf8)
            #expect(oversized != line && oversized.count == line.count)
            #expect(wire.decodeSync(from: oversized, after: 0) == nil)
            #expect(wire.decodeSyncAck(from: oversized, after: 0, revision: .max, desired: full) == nil)
        }
    }

    @Test("Invitations, subscriptions and icon samples are bounded, canonical and epoch scoped")
    func controlFrames() throws {
        let wire = try session()
        let other = try #require(Wire(role: .triggers, incarnation: incarnation, host: host, connectionID: connection, epoch: UUID()))
        let row = TriggerRunChoice(id: UUID(), title: "Desk", token: UUID())
        #expect(wire.encodeControls(.choices([row, row])) == nil)
        let controls = try #require(wire.encodeControls(.choices([row])))
        #expect(wire.decodeControls(from: controls) == .choices([row]))
        #expect(other.decodeControls(from: controls) == nil)
        #expect(try wire.decodeControls(from: replacing(controls, "ignored", with: true)) == nil)
        #expect(wire.encodeControls(.watch(token: row.token, items: ["a", "a"])) == nil)
        #expect(wire.encodeControls(.watch(token: row.token, items: [String(repeating: "a", count: 385)])) == nil)
        let subscription = TriggerControlState.watch(token: row.token, items: ["a", "b"])
        let watch = try #require(wire.encodeControls(subscription))
        #expect(wire.decodeControls(from: watch) == subscription)
        for widthWatch in [TriggerControlState.watchWidth(token: row.token), .watchWidth(token: nil)] {
            let message = try #require(wire.encodeControls(widthWatch))
            #expect(wire.decodeControls(from: message) == widthWatch)
        }
        for width in [TriggerControlCommand.width(token: row.token, points: nil), .width(token: row.token, points: 1728)] {
            let message = try #require(wire.encodeCommand(width, sequence: 3, issued: .now))
            #expect(wire.decodeCommand(from: message, after: 1)?.command == width)
        }
        #expect(wire.encodeCommand(.width(token: row.token, points: -1), sequence: 3, issued: .now) == nil)
        let command = TriggerControlCommand.samples(token: row.token, fingerprints: [Data(repeating: 0, count: 32), nil])
        let now = Date.now
        let packet = try #require(wire.encodeCommand(command, sequence: 7, issued: now))
        #expect(wire.decodeCommand(from: packet, after: 6)?.command == command)
        #expect(wire.decodeCommand(from: packet, after: 6)?.issued == now)
        #expect(wire.decodeCommand(from: packet, after: 7) == nil)
        #expect(other.decodeCommand(from: packet, after: 0) == nil)
        #expect(wire.encodeCommand(.samples(token: row.token, fingerprints: [Data()]), sequence: 7, issued: now) == nil)
        #expect(wire.encodeCommand(command, sequence: 0, issued: now) == nil)
    }

    @Test("An entire import with escaped names and the largest subscription fit the channel")
    func fullCatalog() throws {
        let wire = try session()
        let rows = (0 ..< TriggerControlState.maximumChoices).map { _ in
            TriggerRunChoice(id: UUID(), title: String(repeating: "/", count: 128), token: UUID())
        }
        var received: [TriggerRunChoice] = []
        for controls in TriggerControlState.catalog(rows) {
            let frame = try #require(wire.encodeControls(controls))
            switch try #require(wire.decodeControls(from: frame)) {
            case let .choices(page):
                #expect(received.isEmpty)
                received = page
            case let .moreChoices(after, page):
                #expect(received.last?.token == after)
                received += page
            case .watch, .watchWidth: Issue.record("Unexpected watch")
            }
        }
        #expect(received == rows)
        let ids = (0 ..< TriggerControlState.maximumItems).map { String($0) + String(repeating: "/", count: 382) }
        #expect(wire.encodeControls(.watch(token: UUID(), items: ids)) != nil)
    }
}
