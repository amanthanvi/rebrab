//
//  CallbackRecipientSenderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Security
import Testing
@testable import Thaw

/// An answer goes to the very copy that asked, or to nobody. Two copies of Rebrab share a bundle ID and their
/// modules' URL schemes, and LaunchServices' pick of a handler could start the other one.
@Suite("Callback recipient for a sending copy")
struct CallbackRecipientSenderTests {
    private let callback = URL(string: "com.example.rebrab.module.triggers://get-response")!
    private let installed = URL(fileURLWithPath: "/Applications/Rebrab Dev.app/Contents/Library/Modules/Triggers.app")
    private let sending = URL(fileURLWithPath: "/tmp/candidate/Rebrab.app/Contents/Library/Modules/Triggers.app")
    private let identity = SettingsURISender(bundleIdentifier: "com.example.rebrab.module.triggers", teamIdentifier: "TEAM123456", codeHash: "aa")

    private func sender(pid: pid_t? = 4242, bundle: URL? = nil, schemes: [String]? = nil) -> SettingsURISender {
        var sender = identity
        sender.replyAddress.processIdentifier = pid
        sender.replyAddress.bundleURL = bundle ?? sending
        sender.replyAddress.urlSchemes = schemes ?? ["com.example.rebrab.module.triggers"]
        return sender
    }

    private final class Launches {
        var opened: [URL?] = []
        var activations: [Bool] = []
    }

    private func open(_ sender: SettingsURISender, running: Bool, launches: Launches) -> Bool {
        CallbackRecipient.open(
            callback, answering: sender,
            handler: { _ in installed }, identify: { _ in identity },
            isRunning: { _, _ in running },
            launch: { _, app, configuration in
                launches.opened.append(app)
                launches.activations.append(configuration.activates)
                return true
            }
        )
    }

    @Test("The sending copy gets the answer when it declares the scheme, never the registered handler")
    func sendingCopyAnswered() {
        let launches = Launches()
        #expect(open(sender(schemes: ["COM.EXAMPLE.REBRAB.MODULE.TRIGGERS"]), running: true, launches: launches))
        #expect(launches.opened == [sending])
        #expect(launches.activations == [false], "The reply opens the module in the background")
    }

    @Test("A sender that has gone gets no answer, and nothing is launched")
    func goneSenderLaunchesNothing() {
        let launches = Launches()
        #expect(!open(sender(), running: false, launches: launches))
        #expect(launches.opened.isEmpty)
        #expect(!open(sender(pid: nil), running: true, launches: launches))
        #expect(launches.opened.isEmpty)
    }

    @Test("A sender that doesn't declare the callback's scheme is answered by the handler, after the signature check")
    func otherSchemeUsesTheCheckedHandler() {
        let launches = Launches()
        #expect(open(sender(schemes: ["other"]), running: true, launches: launches))
        #expect(launches.opened == [installed])
        let impostor = SettingsURISender(bundleIdentifier: "com.example.rebrab.module.triggers", teamIdentifier: "OTHER12345", codeHash: "aa")
        #expect(CallbackRecipient.application(
            for: callback, sender: sender(schemes: ["other"]), handler: { _ in installed }, identify: { _ in impostor }, isRunning: { _, _ in true }
        ) == nil)
    }

    @Test("Where an answer goes isn't part of a sender's identity")
    func addressIsNotIdentity() {
        #expect(sender(pid: 1, bundle: sending) == sender(pid: 2, bundle: installed, schemes: []))
        #expect(sender() != SettingsURISender(bundleIdentifier: identity.bundleIdentifier, teamIdentifier: "OTHER12345", codeHash: "aa"))
        #expect(sender() != SettingsURISender(bundleIdentifier: identity.bundleIdentifier, teamIdentifier: "TEAM123456", codeHash: "aa", displayName: "Other"))
    }

    @Test("An answer opens its app in the background, so a reply never brings a module to the front")
    func replyDoesNotActivate() {
        #expect(!CallbackRecipient.replyConfiguration().activates)
    }

    @Test("The PID comes from the audit token's sixth word, and the schemes from the signed Info.plist")
    func pidAndSchemes() {
        var words: [UInt32] = [0, 0, 0, 0, 0, 4242, 0, 0]
        let token = Data(bytes: &words, count: words.count * MemoryLayout<UInt32>.size)
        #expect(SettingsURISender.pid(fromAuditToken: token) == 4242)
        #expect(SettingsURISender.pid(fromAuditToken: Data(count: 8)) == nil)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.app", "CFBundleURLTypes": [["CFBundleURLSchemes": ["one", "two"]], ["CFBundleURLSchemes": ["three"]]]]
        #expect(SettingsURISender.urlSchemes(inInfoPlist: plist) == ["one", "two", "three"])
        let identity = SettingsURISender.identity(fromSigningInfo: [kSecCodeInfoPList as String: plist])
        #expect(identity?.replyAddress.urlSchemes == ["one", "two", "three"])
    }
}
