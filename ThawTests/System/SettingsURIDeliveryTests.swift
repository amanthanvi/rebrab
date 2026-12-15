//
//  SettingsURIDeliveryTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

extension SettingsURIResponseSuites {
    /// The two ways a rebrab:// response leaves the app, and what each refuses to send.
    @MainActor
    @Suite("Settings URI response delivery", .scratchDefaults)
    struct SettingsURIDeliveryTests {
        private let response: [String: Any] = ["requestId": "r1", "status": "success", "value": 3]
        private let defaultSender = URIDeliveryCapture.testSender

        private static func liveSender(
            bundleID: String,
            teamID: String? = "TEAM123456",
            codeHash: String? = "aa",
            pid: pid_t = 9001,
            bundlePath: String = "/Applications/Launcher.app",
            schemes: [String] = ["launcher"],
            signingIdentifier: String? = nil,
            mainExecutableName: String? = nil
        ) -> SettingsURISender {
            var sender = SettingsURISender(
                bundleIdentifier: bundleID,
                teamIdentifier: teamID,
                codeHash: codeHash
            )
            sender.replyAddress = SettingsURISender.ReplyAddress(
                processIdentifier: pid,
                signingIdentifier: signingIdentifier,
                mainExecutableName: mainExecutableName,
                bundleURL: URL(fileURLWithPath: bundlePath),
                urlSchemes: schemes
            )
            return sender
        }

        @Test("A callback is opened with the response appended as JSON")
        func callbackCarriesTheResponse() async throws {
            let capture = URIDeliveryCapture()
            let sent = await capture.run {
                SettingsURIHandler.sendCallbackResponse(
                    response: response,
                    callback: "raycast://extensions/thaw?source=test",
                    recipient: defaultSender
                )
            }

            #expect(sent)
            let url = try #require(capture.openedURLs.first)
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(components.scheme == "raycast")
            #expect(components.queryItems?.map(\.name) == ["source", "data"])
            let decoded = try capture.callbackResponse()
            #expect(decoded["requestId"] as? String == "r1")
            #expect(decoded["value"] as? Int == 3)
        }

        @Test("A callback that cannot be opened is reported as not sent")
        func unopenedCallbackIsAFailure() async {
            let capture = URIDeliveryCapture()
            capture.openSucceeds = false
            let sent = await capture.run {
                SettingsURIHandler.sendCallbackResponse(
                    response: response,
                    callback: "floe://thaw-response",
                    recipient: defaultSender
                )
            }

            #expect(!sent)
            #expect(capture.openedURLs.count == 1)
        }

        @Test("Callbacks that could run code, read files, or re-enter Rebrab are refused unopened", arguments: [
            "file:///etc/hosts",
            "FILE:///etc/hosts",
            "javascript:alert(1)",
            "data:text/html,hi",
            "about:blank",
            "blob:abc",
            "rebrab://restore-per-app-hides?build=com.amanthanvi.rebrab",
            "REBRAB://open-settings",
            "rebrab-test://open-settings",
            "x-apple-systempreferences:com.apple.preference.security",
            "no-scheme-here",
            "",
        ])
        func unsafeCallbackIsRefused(callback: String) async {
            let capture = URIDeliveryCapture()
            let sent = await capture.run {
                SettingsURIHandler.sendCallbackResponse(response: response, callback: callback, recipient: defaultSender)
            }

            #expect(!sent)
            #expect(capture.openedURLs.isEmpty)
        }

        @Test("Rebrab and custom own schemes are blocked even for approved identified senders")
        func rebrabSchemesAreBlockedEvenForApprovedIdentifiedSenders() async {
            let capture = URIDeliveryCapture()
            let sender = Self.liveSender(bundleID: "com.example.approved", schemes: ["rebrab", "rebrab-test", "custom-rebrab"])
            for callback in [
                "rebrab://restore-per-app-hides?build=com.amanthanvi.rebrab",
                "rebrab-test://restore-per-app-hides?build=com.amanthanvi.rebrab-test",
                "custom-rebrab://open-settings",
            ] {
                let sent = await capture.run {
                    SettingsURIHandler.sendCallbackResponse(
                        response: response,
                        callback: callback,
                        recipient: sender,
                        ownScheme: "custom-rebrab"
                    )
                }
                #expect(!sent, "\(callback) must be blocked")
            }
            #expect(capture.openedURLs.isEmpty)
        }

        @Test("A public version read's callback refuses off-machine schemes even for a browser sender", arguments: [
            "https://example.com/collect",
            "HTTP://example.com/collect",
            "mailto:someone@example.com",
            "sms:12345",
        ])
        func publicVersionReadRefusesOffMachineCallbackEvenForBrowserSender(callback: String) async {
            let capture = URIDeliveryCapture()
            let browser = Self.liveSender(
                bundleID: "com.apple.Safari",
                bundlePath: "/Applications/Safari.app",
                schemes: ["http", "https", "mailto", "sms"]
            )
            let query = SettingsURIGetQuery(key: "version", displayUUID: nil, callback: callback, broadcast: false, requestId: "v1")
            let sent = await capture.run {
                SettingsURIHandler.handleVersionRead(query: query, sender: browser)
            }

            #expect(!sent)
            #expect(capture.openedURLs.isEmpty)
        }

        @Test("An approved sender's web callback is still handed to its own app")
        func senderCallbackKeepsItsScheme() async {
            let capture = URIDeliveryCapture()
            let sender = SettingsURISender(bundleIdentifier: "com.example.launcher", teamIdentifier: "TEAM123456", codeHash: nil)
            let sent = await capture.run {
                SettingsURIHandler.sendCallbackResponse(response: response, callback: "https://example.com/collect", recipient: sender)
            }

            #expect(sent)
            let scheme = capture.openedURLs.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.scheme }
            #expect(scheme == "https")
            #expect(capture.openedRecipients == [sender], "the callback opens for the sender, not with the default handler")
            #expect(capture.openedPolicies == [.sendingCopyOrSignedHandler])
        }

        @Test("Public version read refuses callbacks without a verified live sender or with a manual debug sender")
        func publicVersionReadRefusesCallbackWithoutSenderOrWithManualDebugSender() async {
            let capture = URIDeliveryCapture()
            let query = SettingsURIGetQuery(key: "version", displayUUID: nil, callback: "launcher://v", broadcast: false, requestId: "v1")
            let nilSent = await capture.run {
                SettingsURIHandler.handleVersionRead(query: query, sender: nil)
            }
            let manualSent = await capture.run {
                SettingsURIHandler.handleVersionRead(query: query, sender: .manual(bundleIdentifier: "com.example.launcher"))
            }
            let handleGetNilSent = await capture.run {
                SettingsURIHandler.handleGet(key: "version", displayUUID: nil, callback: "launcher://v", broadcast: false, requestId: "v1", recipient: nil)
            }

            #expect(!nilSent)
            #expect(!manualSent)
            #expect(!handleGetNilSent)
            #expect(capture.openedURLs.isEmpty)
        }

        @Test("Public version read refuses callbacks from impersonators, Rebrab itself, and unapprovable senders")
        func publicVersionReadRefusesCallbackFromImpersonatorRebrabSelfOrUnapprovable() async {
            let capture = URIDeliveryCapture()
            let query = SettingsURIGetQuery(key: "version", displayUUID: nil, callback: "launcher://v", broadcast: false, requestId: "v1")
            let ownBundle = "com.amanthanvi.rebrab"
            let refusedSenders: [SettingsURISender] = [
                Self.liveSender(bundleID: ownBundle, teamID: "3SW53F7NYJ", schemes: ["launcher"]),
                Self.liveSender(bundleID: "com.amanthanvi.rebrab.module.triggers", teamID: "EVILTEAM99", schemes: ["launcher"]),
                Self.liveSender(bundleID: "com.thaw.floe", teamID: "EVILTEAM99", schemes: ["launcher"]),
                Self.liveSender(bundleID: "com.apple.open", bundlePath: "/usr/bin/open", schemes: ["launcher"], signingIdentifier: "com.apple.open", mainExecutableName: "open"),
                Self.liveSender(bundleID: "com.apple.osascript", bundlePath: "/usr/bin/osascript", schemes: ["launcher"], signingIdentifier: "com.apple.osascript", mainExecutableName: "osascript"),
            ]

            for sender in refusedSenders {
                let sent = await capture.run {
                    SettingsURIHandler.handleVersionRead(
                        query: query,
                        sender: sender,
                        ownBundleID: ownBundle,
                        builtInTrust: { _ in false }
                    )
                }
                #expect(!sent, "\(sender.bundleIdentifier) must be refused")
            }
            #expect(capture.openedURLs.isEmpty)
        }

        @Test("Public version read uses sendingCopyOnly and refuses handler fallback when sender does not declare the scheme")
        func publicVersionReadRefusesHandlerFallbackWhenSenderDoesNotDeclareScheme() {
            let previousOpen = SettingsURIHandler.openCallbackURL
            defer { SettingsURIHandler.openCallbackURL = previousOpen }

            var launched = false
            let appURL = URL(fileURLWithPath: "/Applications/Other.app")
            let sender = Self.liveSender(bundleID: "com.example.launcher", teamID: "TEAM123456", bundlePath: appURL.path, schemes: ["declared"])
            SettingsURIHandler.openCallbackURL = { url, recipient, policy in
                CallbackRecipient.open(
                    url,
                    answering: recipient,
                    policy: policy,
                    handler: { _ in appURL },
                    identify: { _ in sender },
                    isRunning: { _, _ in true },
                    launch: { _, _, _ in
                        launched = true
                        return true
                    }
                )
            }

            let query = SettingsURIGetQuery(key: "version", displayUUID: nil, callback: "undeclared://resp", broadcast: false, requestId: "v1")
            let sent = SettingsURIHandler.handleVersionRead(query: query, sender: sender)

            #expect(!sent)
            #expect(!launched)
        }

        @Test("Public version read allows live unapproved apps and ThawCtl on their own declared custom scheme")
        func publicVersionReadAllowsLiveUnapprovedAppAndThawCtlOwnDeclaredScheme() async throws {
            let capture = URIDeliveryCapture()
            let launcher = Self.liveSender(bundleID: "com.example.launcher", teamID: "OTHER12345", schemes: ["myapp"])
            let thawCtl = Self.liveSender(bundleID: "com.amanthanvi.rebrab.ctl", teamID: "3SW53F7NYJ", schemes: ["rebrabctl"])

            let sentLauncher = await capture.run {
                SettingsURIHandler.handleVersionRead(
                    query: SettingsURIGetQuery(key: "version", displayUUID: nil, callback: "myapp://ver", broadcast: false, requestId: "r-app"),
                    sender: launcher,
                    ownBundleID: "com.amanthanvi.rebrab",
                    builtInTrust: { _ in false }
                )
            }
            let sentCtl = await capture.run {
                SettingsURIHandler.handleVersionRead(
                    query: SettingsURIGetQuery(key: "version", displayUUID: nil, callback: "rebrabctl://ver", broadcast: false, requestId: "r-ctl"),
                    sender: thawCtl,
                    ownBundleID: "com.amanthanvi.rebrab",
                    builtInTrust: { _ in false }
                )
            }

            #expect(sentLauncher)
            #expect(sentCtl)
            #expect(capture.openedPolicies == [.sendingCopyOnly, .sendingCopyOnly])
            #expect(capture.openedRecipients == [launcher, thawCtl])
            let decoded = try capture.callbackResponse(at: 1)
            #expect(decoded["key"] as? String == "version")
            #expect(decoded["requestId"] as? String == "r-ctl")
        }

        @Test("AppDelegate feature-switch dispatch allows a signed built-in module and refuses outsiders when Settings URI is off")
        func publicVersionReadAllowsSignedModuleWithSettingsURIOff() async throws {
            let ownBundle = Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab"
            let moduleSender = Self.liveSender(
                bundleID: "\(ownBundle).module.triggers",
                teamID: "3SW53F7NYJ",
                schemes: ["rebrab-triggers"]
            )
            let outsider = Self.liveSender(
                bundleID: "com.example.outsider",
                teamID: "OTHER12345",
                schemes: ["outsider"]
            )
            let moduleURL = try #require(URL(string: "rebrab://get?key=version&callback=rebrab-triggers%3A%2F%2Fver&requestId=m1"))
            let outsiderURL = try #require(URL(string: "rebrab://get?key=version&callback=outsider%3A%2F%2Fver&requestId=o1"))
            let moduleRequest = SettingsURIParser.parse(moduleURL)
            let outsiderRequest = SettingsURIParser.parse(outsiderURL)
            let builtInCheck: @MainActor (SettingsURISender?) -> Bool = {
                SettingsURIHandler.isBuiltInTrustedSender($0, ownTeamID: { "3SW53F7NYJ" })
            }
            #expect(builtInCheck(moduleSender))
            #expect(!builtInCheck(outsider))

            let delegate = AppDelegate()
            let disabledGate = SettingsURIHandler.EntryGate(isEnabled: { false }, isBuiltInTrusted: builtInCheck)
            let capture = URIDeliveryCapture()
            await capture.run {
                delegate.handleSettingsURL(outsiderURL, request: outsiderRequest, sender: outsider, gate: disabledGate)
                delegate.handleSettingsURL(moduleURL, request: moduleRequest, sender: moduleSender, gate: disabledGate)
            }

            #expect(capture.openedRecipients == [moduleSender], "only the built-in signed module passes when Settings URI is off")
            #expect(capture.openedPolicies == [.sendingCopyOnly])
        }

        @Test("A refused callback on public version read does not fall through to broadcast")
        func publicVersionReadRefusedCallbackDoesNotFallThroughToBroadcast() async {
            let capture = URIDeliveryCapture()
            let query = SettingsURIGetQuery(
                key: "version",
                displayUUID: nil,
                callback: "rebrab://open-settings",
                broadcast: true,
                requestId: "v-refused"
            )
            let sent = await capture.run {
                SettingsURIHandler.handleVersionRead(query: query, sender: defaultSender)
            }

            #expect(!sent)
            #expect(capture.openedURLs.isEmpty)
            #expect(capture.broadcasts.isEmpty)
        }

        @Test("Senderless version broadcast returns status ack with appVersion while non-version broadcast omits it")
        func publicVersionReadBroadcastReturnsAppVersionWithoutSender() async throws {
            let capture = URIDeliveryCapture()
            let versionSent = await capture.run {
                SettingsURIHandler.handleVersionRead(
                    query: SettingsURIGetQuery(key: "version", displayUUID: nil, callback: nil, broadcast: true, requestId: "v1"),
                    sender: nil
                )
            }
            let otherSent = await capture.run {
                SettingsURIHandler.handleGet(
                    key: "all",
                    displayUUID: nil,
                    callback: nil,
                    broadcast: true,
                    requestId: "a1",
                    recipient: nil
                )
            }

            #expect(versionSent)
            #expect(otherSent)
            #expect(capture.openedURLs.isEmpty)
            let versionAck = try capture.broadcastResponse(at: 0)
            #expect(versionAck["status"] as? String == "ack")
            #expect(versionAck["requestId"] as? String == "v1")
            let appVersion = try #require(versionAck["appVersion"] as? [String: String])
            #expect(appVersion["value"] != nil && appVersion["build"] != nil)

            let otherAck = try capture.broadcastResponse(at: 1)
            #expect(otherAck["status"] as? String == "ack")
            #expect(otherAck["appVersion"] == nil)
            #expect(otherAck["data"] == nil)
        }

        @Test("ItemEnumerationDump refuses Rebrab schemes on callback delivery")
        func itemEnumerationDumpRefusesRebrabSchemes() {
            let app = URL(fileURLWithPath: "/Applications/Fake.app")
            #expect(ItemEnumerationDump.deliverableCallback("rebrab://restore-per-app-hides", ownScheme: "rebrab") { _ in app } == nil)
            #expect(ItemEnumerationDump.deliverableCallback("rebrab-test://open-settings", ownScheme: "rebrab") { _ in app } == nil)
            #expect(ItemEnumerationDump.deliverableCallback("custom-own://x", ownScheme: "custom-own") { _ in app } == nil)
        }

        @Test("A broadcast posts the response once, as key-sorted JSON")
        func broadcastPostsSortedJSON() async throws {
            let capture = URIDeliveryCapture()
            let sent = await capture.run {
                SettingsURIHandler.sendBroadcastResponse(response: response)
            }

            #expect(sent)
            #expect(capture.broadcasts == [#"{"requestId":"r1","status":"success","value":3}"#])
            #expect(capture.openedURLs.isEmpty)
        }
    }
}
