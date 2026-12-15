//
//  ItemEnumerationDumpCallbackTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Where rebrab://dump-items may send its report path and summary.
@MainActor
@Suite("Item dump callback")
struct ItemEnumerationDumpCallbackTests {
    private let sender = "com.amanthanvi.rebrab.ctl"

    private let senderApp = URL(fileURLWithPath: "/Applications/RebrabCtl.app")

    /// handler stands in for the app CallbackRecipient finds: the sender's own app, or another one.
    private func deliverable(_ callback: String?, handler: String? = "com.amanthanvi.rebrab.ctl") -> URLComponents? {
        ItemEnumerationDump.deliverableCallback(callback) { _ in
            handler?.caseInsensitiveCompare(sender) == .orderedSame ? senderApp : nil
        }?.components
    }

    @Test("A callback the approved sender handles is accepted")
    func senderOwnSchemeIsAccepted() throws {
        let components = try #require(deliverable("rebrabctl://response?source=gui"))
        #expect(components.scheme == "rebrabctl")
        #expect(deliverable("rebrabctl://response", handler: "COM.AMANTHANVI.REBRAB.CTL") != nil)
    }

    @Test("A callback another app handles is refused")
    func otherHandlerIsRefused() {
        #expect(deliverable("rebrabctl://response", handler: "com.example.other") == nil)
        #expect(deliverable("rebrabctl://response", handler: nil) == nil)
    }

    @Test("Web, messaging and code schemes are refused even when the sender handles them", arguments: [
        "https://example.com/collect", "http://example.com/collect", "HTTPS://example.com", "ftp://example.com/x",
        "wss://example.com", "mailto:someone@example.com", "sms:123", "file:///tmp/x", "javascript:alert(1)",
        "data:text/plain,x", "x-apple-helpviewer://x",
    ])
    func networkSchemesAreRefused(callback: String) {
        #expect(deliverable(callback) == nil)
    }

    @Test("A missing, empty or scheme-less callback is refused", arguments: [nil, "", "response", "://nothing"] as [String?])
    func malformedCallbackIsRefused(callback: String?) {
        #expect(deliverable(callback) == nil)
    }

    @Test("The callback carries only the file path and a per-app summary")
    func callbackCarriesPathAndSummary() throws {
        let item = ItemEnumerationDump.DumpedItem(
            index: 0, occurrence: 0, role: "AXMenuBarItem", title: "Clock", identifier: nil, description: nil,
            help: "secret help text", valueDescription: nil, stringValue: nil,
            frameX: 0, frameY: 0, frameWidth: 20, frameHeight: 24, childCount: 0, innerAttributes: nil
        )
        let unkeyed = ItemEnumerationDump.DumpedItem(
            index: 1, occurrence: 0, role: nil, title: nil, identifier: nil, description: nil,
            help: nil, valueDescription: nil, stringValue: nil,
            frameX: 0, frameY: 0, frameWidth: 20, frameHeight: 24, childCount: 0, innerAttributes: nil
        )
        let apps = [ItemEnumerationDump.DumpedApp(bundleIdentifier: "com.example.app", processIdentifier: 42, items: [item, unkeyed])]
        let callback = try #require(deliverable("rebrabctl://response?source=gui"))
        let fileURL = URL(fileURLWithPath: "/tmp/item-dump-1.json")

        let url = try #require(ItemEnumerationDump.callbackURL(callback, fileURL: fileURL, apps: apps))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })

        #expect(components.scheme == "rebrabctl")
        #expect(query["source"] == "gui")
        #expect(query["type"] == "item-dump")
        #expect(query["file"] == fileURL.path)
        let data = try #require(query["data"].flatMap(\.self)?.data(using: .utf8))
        let summary = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(summary.count == 1)
        #expect(summary.first?["bundle"] as? String == "com.example.app")
        #expect(summary.first?["count"] as? Int == 2)
        #expect(summary.first?["keyed"] as? Int == 1)
        #expect(!url.absoluteString.contains("secret"), "Item attributes stay in the file")
    }

    @Test("The reply opens the confirmed app in the background, with the file's path and summary")
    func replyOpensInTheBackground() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ItemEnumerationDumpCallbackTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appending(path: "item-dump-1.json")
        let apps = [ItemEnumerationDump.DumpedApp(bundleIdentifier: "com.example.app", processIdentifier: 42, items: [])]
        try JSONEncoder().encode(ItemEnumerationDump.Report(timestamp: "now", apps: apps, discovery: nil, drawnBars: nil)).write(to: fileURL)
        let callback = try #require(deliverable("rebrabctl://response"))

        var launches: [(url: URL, app: URL?, activates: Bool)] = []
        ItemEnumerationDump.respond(fileURL: fileURL, callback: callback, app: senderApp) { url, app, configuration in
            launches.append((url, app, configuration.activates))
            return true
        }

        try #require(launches.count == 1)
        let launch = launches[0]
        #expect(launch.app == senderApp)
        #expect(launch.activates == false, "A reply never brings the sender to the front")
        let query = URLComponents(url: launch.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(launch.url.scheme == "rebrabctl")
        #expect(query.first { $0.name == "file" }?.value == fileURL.path)
        #expect(query.first { $0.name == "data" }?.value?.contains("com.example.app") == true)
    }
}
