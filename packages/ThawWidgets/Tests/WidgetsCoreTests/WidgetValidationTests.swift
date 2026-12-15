//
//  WidgetValidationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import WidgetsCore

@Suite("A widget is checked before it is saved, and what it opens is checked when it runs")
struct WidgetValidationTests {
    private func widget(_ title: String = "W", nodes: [WidgetNode]? = nil) -> WidgetDefinition {
        WidgetDefinition(title: title, nodes: nodes ?? [WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "x")))])
    }

    @Test("A sound widget has no issues")
    func fine() {
        #expect(WidgetValidator.issues(in: widget(), among: []).isEmpty)
    }

    @Test("Titles must be present and unique, ignoring case and spaces")
    func titles() {
        #expect(WidgetValidator.issues(in: widget("  "), among: []) == [.emptyTitle])
        let other = widget("Memory")
        #expect(WidgetValidator.issues(in: widget(" memory "), among: [other]) == [.duplicateTitle])
        // A widget doesn't clash with itself.
        #expect(WidgetValidator.issues(in: other, among: [other]).isEmpty)
    }

    @Test("A unique title adds the first free number")
    func uniqueTitles() {
        let all = [widget("New Widget"), widget("New Widget 2")]
        #expect(WidgetValidator.uniqueTitle("New Widget", among: all) == "New Widget 3")
        #expect(WidgetValidator.uniqueTitle("Other", among: all) == "Other")
        #expect(WidgetValidator.uniqueTitle("New Widget", among: all, excluding: all[0].id) == "New Widget")
    }

    @Test("A widget needs an output, valid references and no loops")
    func structure() {
        #expect(WidgetValidator.issues(in: widget(nodes: [WidgetNode(id: "c", name: "CPU", kind: .cpu)]), among: []) == [.noOutput])
        let dangling = widget(nodes: [WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["gone"])])
        #expect(WidgetValidator.issues(in: dangling, among: []) == [.missingInput(node: "t")])
        let gated = widget(nodes: [WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), gate: "gone")])
        #expect(WidgetValidator.issues(in: gated, among: []) == [.missingInput(node: "t")])
        let loop = widget(nodes: [
            WidgetNode(id: "a", name: "A", kind: .delay(DelaySettings()), inputs: ["b"]),
            WidgetNode(id: "b", name: "B", kind: .delay(DelaySettings()), inputs: ["a"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings())),
        ])
        #expect(WidgetValidator.issues(in: loop, among: []).contains { if case .cycle = $0 { true } else { false } })
    }

    @Test("A menu entry's action is checked on save")
    func actionOnSave() {
        let bad = widget(nodes: [WidgetNode(id: "m", name: "M", kind: .menu(MenuSettings(entries: [
            MenuEntry(id: "e", title: "Go", action: .openURL("javascript:alert(1)")),
        ]))), WidgetNode(id: "t", name: "T", kind: .text(TextSettings()))])
        #expect(WidgetValidator.issues(in: bad, among: []) == [.disallowedAction(node: "m")])
    }

    @Test("A menu alone is not enough: it needs an icon, text or graph to hang off")
    func menuAloneIsNoOutput() {
        let menuOnly = widget(nodes: [WidgetNode(id: "m", name: "M", kind: .menu(MenuSettings(entries: [MenuEntry(id: "e", title: "x")])))])
        #expect(WidgetValidator.issues(in: menuOnly, among: []) == [.noOutput])
        #expect(WidgetIssue.noOutput.message.contains("menu alone"))
        for kind in [NodeKind.icon(IconSettings()), .text(TextSettings()), .graph(GraphSettings())] {
            #expect(WidgetValidator.issues(in: widget(nodes: [WidgetNode(id: "o", name: "O", kind: kind)]), among: []).isEmpty)
        }
    }

    @Test("A loop through a gate or a menu entry's input is found")
    func loopsThroughGatesAndMenus() {
        let viaGate = widget(nodes: [
            WidgetNode(id: "a", name: "A", kind: .onOff(OnOffSettings()), inputs: ["t"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), gate: "a"),
        ])
        #expect(WidgetValidator.issues(in: viaGate, among: []).contains { if case .cycle = $0 { true } else { false } })
        let menu = WidgetNode(id: "m", name: "M", kind: .menu(MenuSettings(entries: [MenuEntry(id: "e", title: "x", input: "a")])))
        #expect(widget(nodes: [menu]).references(of: menu) == ["a"])
    }

    @Test("Only web, mail and System Settings links open", arguments: [
        ("https://example.com/a?b=c", true),
        ("HTTP://example.com", true),
        ("mailto:me@example.com", true),
        ("x-apple.systempreferences:com.apple.Network-Settings.extension", true),
        ("file:///Applications/Calculator.app", false),
        ("javascript:alert(1)", false),
        ("ssh://host", false),
        ("not a url", false),
        ("", false),
        ("http://", false),
        ("https:///path", false),
        ("https:example", false),
        ("https://example.com", true),
    ])
    func urls(target: String, allowed: Bool) {
        #expect((ActionPolicy.url(for: .openURL(target)) != nil) == allowed)
    }

    private struct FakeFiles: ActionFileSystem {
        var kinds: [String: ActionFileKind]
        func kind(at url: URL) -> ActionFileKind? { kinds[url.path] }
    }

    @Test("An app, a folder or a plain document opens; a program or a missing path doesn't")
    func files() {
        let files = FakeFiles(kinds: [
            "/Applications/Calculator.app": .package,
            "/Users/x/notes.txt": .file(isExecutable: false),
            "/usr/bin/true": .file(isExecutable: true),
        ])
        func allowed(_ path: String) -> Bool { ActionPolicy.isAllowed(.openFile(path), fileSystem: files) }
        #expect(allowed("/Applications/Calculator.app"))
        #expect(allowed("/Users/x/notes.txt"))
        #expect(allowed("/Applications/../Applications/Calculator.app"))
        #expect(!allowed("/usr/bin/true"))
        #expect(!allowed("/nowhere"))
        #expect(!allowed("relative/path"))
        #expect(!allowed(""))
    }

    @Test("Nothing that runs or installs when opened is opened, whatever its permissions say", arguments: [
        "/Users/x/Flow.workflow", "/Users/x/Do.action", "/Users/x/Tool.scptd", "/Users/x/Setup.pkg", "/Users/x/Setup.mpkg",
        "/Users/x/Plugin.bundle", "/Users/x/Plugin.saver", "/Users/x/Pane.prefpane",
        // Bundle types macOS knows nothing of here, as the folder a plain disk read reports them.
        "/Users/x/Install.dist", "/Users/x/Share.appex", "/Users/x/Lib.framework", "/Users/x/Look.qlgenerator",
        "/Users/x/Import.mdimporter", "/Users/x/Ext.systemextension", "/Users/x/Do.service",
    ])
    func bundlesAreRefused(path: String) {
        for kind in [ActionFileKind.folder, .package] {
            let files = FakeFiles(kinds: [path: kind])
            #expect(!ActionPolicy.isAllowed(.openFile(path), fileSystem: files))
        }
    }

    @Test("Scripts, launchers and internet locations are refused even without the executable bit", arguments: [
        "/Users/x/a.applescript", "/Users/x/a.scpt", "/Users/x/a.terminal", "/Users/x/a.webloc", "/Users/x/a.inetloc",
        "/Users/x/a.command", "/Users/x/a.sh", "/Users/x/a.zsh", "/Users/x/a.py", "/Users/x/a.url", "/Users/x/a.mobileconfig",
        "/Users/x/Setup.pkg", "/Users/x/Setup.MPKG", "/Users/x/a.fileloc", "/Users/x/Run.shortcut",
    ])
    func launchersAreRefused(path: String) {
        let files = FakeFiles(kinds: [path: .file(isExecutable: false)])
        #expect(!ActionPolicy.isAllowed(.openFile(path), fileSystem: files))
    }

    @Test("Apps, plain folders and ordinary documents still open", arguments: [
        ("/Applications/Calculator.app", ActionFileKind.package),
        ("/Users/x/Projects", .folder),
        ("/Users/x/My.Project", .folder),
        ("/Users/x/notes.txt", .file(isExecutable: false)),
        ("/Users/x/report.pdf", .file(isExecutable: false)),
        ("/Users/x/photo.jpg", .file(isExecutable: false)),
    ])
    func ordinaryThingsOpen(path: String, kind: ActionFileKind) {
        #expect(ActionPolicy.isAllowed(.openFile(path), fileSystem: FakeFiles(kinds: [path: kind])))
    }

    @Test("A kind this version doesn't run is refused, not guessed at")
    func unknownKind() {
        #expect(!ActionPolicy.isAllowed(WidgetAction(kind: "runAppleScript", target: "date")))
        #expect(!WidgetAction.runnableKinds.contains("runAppleScript"))
    }

    @Test("A widget a newer version saved with an action kind this one doesn't know can still be saved, and isn't run")
    func futureActionKindSaves() {
        let widget = WidgetDefinition(title: "Future", nodes: [
            WidgetNode(id: "t", name: "Label", kind: .text(TextSettings(template: "hi"))),
            WidgetNode(id: "m", name: "Menu", kind: .menu(MenuSettings(entries: [
                MenuEntry(id: "e", title: "Later", input: nil, action: WidgetAction(kind: "futureAction", target: "anything")),
            ]))),
        ])
        #expect(WidgetValidator.issues(in: widget, among: []).isEmpty)
        #expect(!ActionPolicy.isAllowed(WidgetAction(kind: "futureAction", target: "anything")))
    }

    @Test("The real disk tells an app from a program")
    func realDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ActionPolicyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appending(path: "note.txt")
        let script = folder.appending(path: "run.sh")
        try Data("hi".utf8).write(to: note)
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #expect(ActionPolicy.isAllowed(.openFile(note.path)))
        #expect(ActionPolicy.isAllowed(.openFile(folder.path)))
        #expect(!ActionPolicy.isAllowed(.openFile(script.path)))
    }

    @Test("A link is judged as what it points at")
    func links() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ActionPolicyLinks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workflow = folder.appending(path: "Flow.workflow")
        try FileManager.default.createDirectory(at: workflow, withIntermediateDirectories: true)
        let location = folder.appending(path: "site.webloc")
        let note = folder.appending(path: "note.txt")
        try Data("x".utf8).write(to: location)
        try Data("hi".utf8).write(to: note)
        func link(_ name: String, to target: URL) throws -> String {
            let url = folder.appending(path: name)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            return url.path
        }
        #expect(!ActionPolicy.isAllowed(.openFile(try link("notes.txt", to: workflow))))
        #expect(!ActionPolicy.isAllowed(.openFile(try link("readme.txt", to: location))))
        #expect(ActionPolicy.isAllowed(.openFile(try link("other.txt", to: note))))
    }

    @Test("A Finder alias is judged as what it points at, and an alias that can't be followed is refused")
    func aliases() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ActionPolicyAliases-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workflow = folder.appending(path: "Flow.workflow")
        try FileManager.default.createDirectory(at: workflow, withIntermediateDirectories: true)
        let location = folder.appending(path: "site.webloc")
        let note = folder.appending(path: "note.txt")
        let gone = folder.appending(path: "gone.txt")
        try Data("x".utf8).write(to: location)
        try Data("hi".utf8).write(to: note)
        try Data("bye".utf8).write(to: gone)
        func alias(_ name: String, to target: URL) throws -> String {
            let url = folder.appending(path: name)
            try URL.writeBookmarkData(try target.bookmarkData(options: .suitableForBookmarkFile), to: url)
            return url.path
        }
        #expect(!ActionPolicy.isAllowed(.openFile(try alias("notes.txt", to: workflow))))
        #expect(!ActionPolicy.isAllowed(.openFile(try alias("readme.txt", to: location))))
        #expect(!ActionPolicy.isAllowed(.openFile(try alias("true.txt", to: URL(fileURLWithPath: "/usr/bin/true")))))
        #expect(ActionPolicy.isAllowed(.openFile(try alias("other.txt", to: note))))
        let broken = try alias("broken.txt", to: gone)
        try FileManager.default.removeItem(at: gone)
        #expect(!ActionPolicy.isAllowed(.openFile(broken)))
        // An alias of an alias is followed all the way.
        let chained = try alias("chain.txt", to: URL(fileURLWithPath: try alias("middle.txt", to: workflow)))
        #expect(!ActionPolicy.isAllowed(.openFile(chained)))
        // Links and aliases mixed are followed too.
        let linkToWorkflow = folder.appending(path: "flow-link.txt")
        try FileManager.default.createSymbolicLink(at: linkToWorkflow, withDestinationURL: workflow)
        #expect(!ActionPolicy.isAllowed(.openFile(try alias("alias-of-link.txt", to: linkToWorkflow))))
        let linkToAlias = folder.appending(path: "link-to-alias.txt")
        try FileManager.default.createSymbolicLink(at: linkToAlias, withDestinationURL: URL(fileURLWithPath: chained))
        #expect(!ActionPolicy.isAllowed(.openFile(linkToAlias.path)))
    }

    @Test("A folder the system reaches through a link opens, and a link that leads nowhere or loops is refused")
    func systemLinks() throws {
        // `/tmp` is itself a link to `/private/tmp`; following it must not go round in a circle.
        for path in ["/tmp", "/private/tmp", "/etc", "/var"] {
            #expect(ActionPolicy.isAllowed(.openFile(path)), "\(path)")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "ActionPolicySystemLinks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let toTmp = folder.appending(path: "scratch")
        try FileManager.default.createSymbolicLink(at: toTmp, withDestinationURL: URL(fileURLWithPath: "/tmp"))
        #expect(ActionPolicy.isAllowed(.openFile(toTmp.path)))
        let dangling = folder.appending(path: "dangling.txt")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: folder.appending(path: "missing.txt"))
        #expect(!ActionPolicy.isAllowed(.openFile(dangling.path)))
        let first = folder.appending(path: "a.txt")
        let second = folder.appending(path: "b.txt")
        try FileManager.default.createSymbolicLink(at: first, withDestinationURL: second)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: first)
        #expect(!ActionPolicy.isAllowed(.openFile(first.path)))
    }

    @Test("A plain file named like an app isn't opened")
    func fileNamedLikeAnApp() {
        let files = FakeFiles(kinds: ["/Users/me/notes.app": .file(isExecutable: false)])
        #expect(!ActionPolicy.isAllowed(.openFile("/Users/me/notes.app"), fileSystem: files))
    }

    @Test("A package on the real disk is refused unless it is an app, and a plain folder opens")
    func realPackages() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ActionPolicyPackages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Share.appex", "Install.dist", "Lib.framework", "Plain", "My.Project"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        #expect(!ActionPolicy.isAllowed(.openFile(folder.appending(path: "Share.appex").path)))
        #expect(!ActionPolicy.isAllowed(.openFile(folder.appending(path: "Install.dist").path)))
        #expect(!ActionPolicy.isAllowed(.openFile(folder.appending(path: "Lib.framework").path)))
        #expect(ActionPolicy.isAllowed(.openFile(folder.appending(path: "Plain").path)))
        #expect(ActionPolicy.isAllowed(.openFile(folder.appending(path: "My.Project").path)))
        #expect(ActionPolicy.isAllowed(.openFile("/System/Applications/Calculator.app")))
    }
}

@MainActor
@Suite("The editor doesn't look at the file system on every redraw")
struct AllowedActionCacheTests {
    @Test("An action is looked at once within its lifetime, and again after it")
    func looksOnce() {
        let start = Date(timeIntervalSinceReferenceDate: 9000)
        var asked = 0
        let action = WidgetAction(kind: WidgetAction.runScript, target: "/cache/test/\(UUID().uuidString)")
        let ask: (WidgetAction) -> Bool = { _ in asked += 1; return true }
        for offset in [0.0, 0.5, 2.9] {
            #expect(AllowedActionCache.isAllowed(action, now: start.addingTimeInterval(offset), ask: ask))
        }
        #expect(asked == 1)
        #expect(AllowedActionCache.isAllowed(action, now: start.addingTimeInterval(3.5), ask: ask))
        #expect(asked == 2)
    }
}
