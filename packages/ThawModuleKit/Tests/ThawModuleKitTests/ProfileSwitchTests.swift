//
//  ProfileSwitchTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("Profile switch event")
struct ProfileSwitchTests {
    private let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let previousID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let switchID = UUID(uuidString: "22222222-3333-4444-5555-666666666666")!

    @Test("A profile switch frame round-trips through v:1 JSON framing with its switchID")
    func roundTripsProfileSwitchFrame() throws {
        let event = ProfileSwitch(
            switchID: switchID,
            profileID: id,
            profileName: "Work",
            previousProfileID: previousID,
            previousProfileName: "Home"
        )
        let encoded = try #require(ModuleEventFraming.encode(.profileSwitch(sequence: 7, switchID: switchID, phase: .willApply, event: event)))
        #expect(encoded.last == 0x0A)
        let line = encoded.dropLast()
        let decoded = ModuleEventFraming.decodeHostEvent(from: Data(line))
        #expect(decoded == .profileSwitch(sequence: 7, switchID: switchID, phase: .willApply, event: event))
    }

    @Test("Active profile changed carries frozen v:1 revision, ownershipToken and origin")
    func roundTripsActiveProfileChangedFrame() throws {
        let token = UUID()
        let event = ModuleHostEvent.activeProfileChanged(
            sequence: 3,
            revision: 9,
            activeProfileID: id,
            activeProfileName: "Work",
            ownershipToken: token,
            origin: .profileApply(requestID: "req-1")
        )
        let encoded = try #require(ModuleEventFraming.encode(event))
        let decoded = ModuleEventFraming.decodeHostEvent(from: Data(encoded.dropLast()))
        #expect(decoded == event)
    }

    @Test("Profile names are truncated on Unicode scalar boundaries to 512 UTF-8 bytes")
    func truncatesLongProfileNamesSafely() throws {
        let longEmoji = String(repeating: "🍎", count: 200) // 800 UTF-8 bytes
        let truncated = ModuleEventFraming.truncateUTF8(longEmoji)
        #expect(truncated.utf8.count <= ModuleEventFraming.maxProfileNameUTF8Bytes)
        #expect(truncated.utf8.count == 512)
        #expect(truncated.count == 128)

        let event = ProfileSwitch(
            switchID: switchID,
            profileID: id,
            profileName: longEmoji,
            previousProfileID: nil,
            previousProfileName: nil
        )
        let encoded = try #require(ModuleEventFraming.encode(.profileSwitch(sequence: 1, switchID: switchID, phase: .didApply, event: event)))
        #expect(encoded.count <= ModuleEventFraming.maxLineBytes)
        let decoded = try #require(ModuleEventFraming.decodeHostEvent(from: Data(encoded.dropLast())))
        if case let .profileSwitch(_, _, _, decodedEvent) = decoded {
            #expect(decodedEvent.profileName == truncated)
        } else {
            Issue.record("Expected profileSwitch frame")
        }
    }

    @Test("Framing rejects unknown protocol version, unknown tags, NUL bytes, and oversize lines")
    func rejectsMalformedAndOversizeFrames() {
        let unknownVersion = Data(#"{"v":2,"type":"hostQuitting","sequence":1}"#.utf8)
        let unknownTag = Data(#"{"v":1,"type":"unexpected","sequence":1}"#.utf8)
        let withNUL = Data([0x7B, 0x00, 0x7D])
        let oversize = Data(repeating: 0x20, count: ModuleEventFraming.maxLineBytes + 1)

        #expect(ModuleEventFraming.decodeHostEvent(from: unknownVersion) == nil)
        #expect(ModuleEventFraming.decodeHostEvent(from: unknownTag) == nil)
        #expect(ModuleEventFraming.decodeHostEvent(from: withNUL) == nil)
        #expect(ModuleEventFraming.decodeHostEvent(from: oversize) == nil)
        #expect(ModuleEventFraming.decodeClientEvent(from: unknownVersion) == nil)
        #expect(ModuleEventFraming.decodeClientEvent(from: unknownTag) == nil)
        #expect(ModuleEventFraming.decodeClientEvent(from: withNUL) == nil)
        #expect(ModuleEventFraming.decodeClientEvent(from: oversize) == nil)
    }
}

@Suite("Module launch environment")
struct ModuleLaunchEnvironmentTests {
    @Test("The host Rebrab passes at launch wins")
    func prefersTheLaunchEnvironment() {
        let host = ModuleLaunchEnvironment.hostBundleIdentifier(
            environment: [ModuleLaunchEnvironment.hostBundleIdentifierKey: "com.example.Thaw.debug"],
            bundleIdentifier: "com.example.Thaw.module.triggers"
        )
        #expect(host == "com.example.Thaw.debug")
    }

    @Test("A module opened by hand reads the host from its own bundle ID")
    func fallsBackToTheBundleID() {
        let host = ModuleLaunchEnvironment.hostBundleIdentifier(environment: [:], bundleIdentifier: "com.example.Thaw.module.triggers")
        #expect(host == "com.example.Thaw")
    }

    @Test("A bundle ID that isn't a module's names no host")
    func noHostOutsideAModule() {
        #expect(ModuleLaunchEnvironment.hostBundleIdentifier(environment: [:], bundleIdentifier: "com.example.Other") == nil)
        #expect(ModuleLaunchEnvironment.hostBundleIdentifier(environment: [:], bundleIdentifier: nil) == nil)
    }

    @Test("Host socket path hint is read only when non-empty")
    func hostSocketPathHint() {
        #expect(ModuleLaunchEnvironment.hostSocketPath(environment: [:]) == nil)
        #expect(ModuleLaunchEnvironment.hostSocketPath(environment: [ModuleLaunchEnvironment.hostSocketPathKey: ""]) == nil)
        #expect(
            ModuleLaunchEnvironment.hostSocketPath(environment: [ModuleLaunchEnvironment.hostSocketPathKey: "/tmp/e-1.sock"])
                == "/tmp/e-1.sock"
        )
    }
}
