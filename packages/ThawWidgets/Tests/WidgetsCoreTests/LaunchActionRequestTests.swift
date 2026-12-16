//
//  LaunchActionRequestTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import WidgetsCore

/// The Debug-only argument that runs one widget menu entry's action once, for a live check on a bar where the item
/// can't be pressed. It runs only a few harmless kinds, and never asks macOS a question.
@MainActor
@Suite("Run an action at launch")
struct LaunchActionRequestTests {
    private static let widgetID = UUID(uuidString: "C0230000-0000-4000-8000-0000000000AA")!

    private static func library(_ actions: [(id: String, action: WidgetAction?)], enabled: Bool = true) -> WidgetLibrary {
        let entries = actions.map { MenuEntry(id: $0.id, title: $0.id, action: $0.action) }
        let widget = WidgetDefinition(id: widgetID, title: "Seed", isEnabled: enabled, nodes: [
            WidgetNode(id: "text", name: "Label", kind: .text(TextSettings(template: "S"))),
            WidgetNode(id: "menu", name: "Menu", kind: .menu(MenuSettings(entries: entries))),
        ])
        return WidgetLibrary(widgets: [widget])
    }

    private static func request(_ entry: String) -> LaunchActionRequest.Request {
        .init(widgetID: widgetID, entryID: entry)
    }

    private final class Lines {
        var all: [String] = []
    }

    private func run(
        _ entry: String, _ action: WidgetAction?, env: FakeEnvironment, enabled: Bool = true, lines: Lines = Lines()
    ) async -> [String] {
        await LaunchActionRequest.run(
            Self.request(entry), in: Self.library([(entry, action)], enabled: enabled), environment: env
        ) { lines.all.append($0) }
        return lines.all
    }

    // MARK: Reading the argument

    @Test("The argument is read as a widget id and an entry id")
    func parses() {
        let id = Self.widgetID.uuidString
        #expect(LaunchActionRequest.request(in: ["x", LaunchActionRequest.argument, "\(id)/doc"]) == Self.request("doc"))
        #expect(LaunchActionRequest.request(in: [LaunchActionRequest.argument, "\(id)/a/b"]) == Self.request("a/b"))
    }

    @Test("A missing, malformed or empty request is nothing", arguments: [
        [], ["-RebrabWidgetsRunActionOnStart"], ["-RebrabWidgetsRunActionOnStart", "nothing"],
        ["-RebrabWidgetsRunActionOnStart", "not-a-uuid/doc"], ["-RebrabWidgetsRunActionOnStart", "C0230000-0000-4000-8000-0000000000AA/"],
        ["-RebrabWidgetsRunActionOnStart", "C0230000-0000-4000-8000-0000000000AA"],
    ] as [[String]])
    func malformed(arguments: [String]) {
        #expect(LaunchActionRequest.request(in: arguments) == nil)
    }

    // MARK: What may run

    @Test("The four allowed kinds run, each through the runner", arguments: [
        (WidgetAction.beep, "", "beep"),
        (WidgetAction.mute, "mute", "mute on"),
        (WidgetAction.openFile, "/System/Applications/Calculator.app", "open file:///System/Applications/Calculator.app/"),
    ] as [(String, String, String)])
    func allowedRun(kind: String, target: String, call: String) async {
        let env = FakeEnvironment()
        let lines = await run("e", WidgetAction(kind: kind, target: target), env: env)
        #expect(env.calls == [call])
        #expect(lines.count == 1 && lines[0].hasPrefix("ran \(kind)"))
        if kind == WidgetAction.openFile {
            #expect(lines.first?.contains(target) == false, "the public log names no file's path")
        }
    }

    @Test("Light or Dark runs only when macOS has already said yes, and then goes through the runner")
    func appearanceWithConsent() async {
        let env = FakeEnvironment()
        let lines = await run("e", WidgetAction(kind: WidgetAction.appearance, target: "dark"), env: env)
        #expect(env.calls == ["consent com.apple.systemevents", "authorize com.apple.systemevents", "applescript"])
        #expect(env.scripts == ["tell application \"System Events\" to tell appearance preferences to set dark mode to true"])
        #expect(lines.count == 1 && lines[0].hasPrefix("ran appearance dark"))
    }

    @Test("Without a yes already on record, Light or Dark sends nothing and never asks", arguments: [
        ControlConsent.wouldAsk, .denied, .unknown,
    ])
    func appearanceWithoutConsent(consent: ControlConsent) async {
        let env = FakeEnvironment()
        env.consent = consent
        let lines = await run("e", WidgetAction(kind: WidgetAction.appearance, target: "dark"), env: env)
        #expect(env.calls == ["consent com.apple.systemevents"], "no question to macOS, and no script")
        #expect(lines.count == 1 && lines[0].hasPrefix("not run: no Automation consent"))
    }

    @Test("Every other kind is refused with no call to the runner, and says so", arguments: [
        WidgetAction.emptyTrash, WidgetAction.performShortcut, WidgetAction.desktopIcons, WidgetAction.lockScreen, WidgetAction.lockImmediately,
        WidgetAction.openTrash, WidgetAction.runScript, WidgetAction.openURL, "somethingAddedLater",
    ])
    func refusedKinds(kind: String) async {
        let env = FakeEnvironment()
        let lines = await run("e", WidgetAction(kind: kind, target: "x"), env: env)
        #expect(env.calls.isEmpty, "\(kind) reached the environment: \(env.calls)")
        #expect(lines.count == 1 && lines[0].hasPrefix("not run: the \(kind) action is not one this argument may run"))
    }

    @Test("The allowed kinds are exactly the four, so a kind added later is refused until it is added on purpose")
    func allowlistIsPinned() {
        #expect(LaunchActionRequest.allowedKinds == ["appearance", "beep", "mute", "openFile"])
    }

    @Test("A request for a widget or entry that isn't there, a switched-off widget, or an entry with no action does nothing")
    func nothingToRun() async {
        let env = FakeEnvironment()
        let beep = WidgetAction(kind: WidgetAction.beep, target: "")
        var lines = Lines()
        await LaunchActionRequest.run(
            .init(widgetID: UUID(), entryID: "e"), in: Self.library([("e", beep)]), environment: env
        ) { lines.all.append($0) }
        await LaunchActionRequest.run(Self.request("missing"), in: Self.library([("e", beep)]), environment: env) { lines.all.append($0) }
        await LaunchActionRequest.run(Self.request("e"), in: Self.library([("e", nil)]), environment: env) { lines.all.append($0) }
        await LaunchActionRequest.run(Self.request("e"), in: Self.library([("e", beep)], enabled: false), environment: env) { lines.all.append($0) }
        #expect(env.calls.isEmpty)
        #expect(lines.all == [
            "not run: no widget with that id", "not run: no menu entry with that id",
            "not run: the entry has no action", "not run: the widget is switched off",
        ])
        lines = Lines()
    }
}
