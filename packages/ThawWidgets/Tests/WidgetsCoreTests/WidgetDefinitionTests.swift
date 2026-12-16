//
//  WidgetDefinitionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import WidgetsCore

@Suite("A widget definition is saved as versioned JSON that later versions can extend")
struct WidgetDefinitionTests {
    /// Every kind the format knows, in saved order.
    private func everyKind() -> [NodeKind] {
        NodeKind.sourceChoices(includingNowPlaying: true) + NodeKind.logicChoices + NodeKind.outputChoices
    }

    @Test("Ambiguous saved widget or step IDs are preserved without activating a flow")
    func duplicateIdentities() throws {
        let first = WidgetTemplate.controls.draft(among: [])
        var second = first
        second.title = "Copy"
        var duplicateNode = WidgetTemplate.gpu.draft(among: [])
        duplicateNode.nodes.append(duplicateNode.nodes[0])
        var duplicateEntry = WidgetTemplate.controls.draft(among: [])
        let entry = MenuEntry(id: "x", title: "Action")
        duplicateEntry.nodes.append(WidgetNode(id: "menu", name: "Menu", kind: .menu(MenuSettings(entries: [entry, entry]))))
        let valid = WidgetTemplate.gpu.draft(among: [])
        let library = WidgetLibrary(widgets: [first, second, duplicateNode, duplicateEntry, valid])
        let restored = WidgetLibrary.decode(try library.encoded())
        #expect(restored.widgets == [valid])
        #expect(restored.unreadable.count == 4)
        #expect(try WidgetLibrary.decode(restored.encoded()) == restored)
        #expect(!WidgetValidator.issues(in: duplicateNode, among: []).isEmpty)
        #expect(!WidgetValidator.issues(in: duplicateEntry, among: []).isEmpty)
    }

    @Test("The editor and template list include Now playing in the shipping build")
    func offeredInRelease() {
        #expect(NowPlayingReport.isOffered)
        #expect(NodeKind.sourceChoices.contains(.nowPlaying(NowPlayingSettings())))
        #expect(WidgetTemplate.available().contains(.nowPlaying))
    }

    @Test("The editor offers Now playing only when the host supports it")
    func availableSources() {
        let node = NodeKind.nowPlaying(NowPlayingSettings())
        #expect(NodeKind.sourceChoices.contains(node) == NowPlayingReport.isOffered)
        #expect(!NodeKind.sourceChoices(includingNowPlaying: false).contains(node))
        #expect(NodeKind.sourceChoices(includingNowPlaying: true).contains(node))
    }

    @Test("Every kind of step and every kind of action survives a save and a load")
    func roundTrip() throws {
        var widget = WidgetDefinition(title: "All")
        for (index, kind) in everyKind().enumerated() {
            widget.nodes.append(WidgetNode(id: "n\(index)", name: kind.title, kind: kind, inputs: ["n0"], gate: "n1"))
        }
        let targets = [
            WidgetAction.openURL: "https://example.com", WidgetAction.openFile: "/Applications/Calculator.app",
            WidgetAction.runScript: "/Users/x/run.sh", WidgetAction.performShortcut: "cmd+shift+4",
            WidgetAction.appearance: "toggle", WidgetAction.mute: "mute", WidgetAction.desktopIcons: "hide",
        ]
        let entries = WidgetAction.runnableKinds.map { kind in
            MenuEntry(id: kind, title: WidgetAction.title(forKind: kind), input: "n0", action: WidgetAction(kind: kind, target: targets[kind] ?? ""))
        }
        widget.nodes.append(WidgetNode(id: "m", name: "Menu", kind: .menu(MenuSettings(entries: entries))))
        let library = WidgetLibrary(widgets: [widget])
        let loaded = WidgetLibrary.decode(try library.encoded())
        #expect(loaded.widgets == [widget])
        #expect(loaded.unreadable.isEmpty)
        #expect(entries.count == WidgetAction.runnableKinds.count)
        #expect(Set(entries.compactMap(\.action?.kind)) == Set(WidgetAction.runnableKinds))
    }

    @Test("The saved names of the kinds never change")
    func savedTypeNames() {
        #expect(everyKind().map(\.typeName) == [
            "cpu", "gpu", "memory", "network", "battery", "wifi", "audio", "itemImage", "random", "script", "urlRequest", "nowPlaying", "timer",
            "fileContents", "weather",
            "variable", "onOff", "switch", "delay", "forDuration", "icon", "text", "graph", "menu",
        ])
    }

    @Test("The format version is written, and a missing one reads as the current one")
    func versionIsWritten() throws {
        let data = try WidgetLibrary(widgets: [WidgetDefinition(title: "A")]).encoded()
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"version\":\(WidgetDefinition.currentVersion)"))
        let bare = Data(#"{"version":1,"widgets":[{"id":"\#(UUID().uuidString)","title":"Bare"}]}"#.utf8)
        let widget = try #require(WidgetLibrary.decode(bare).widgets.first)
        #expect(widget.version == WidgetDefinition.currentVersion)
        #expect(widget.isEnabled)
        #expect(widget.nodes.isEmpty)
    }

    @Test("A node type from a later version is kept and written back unchanged")
    func unknownNodeSurvives() throws {
        let id = UUID().uuidString
        let saved = Data("""
        {"version":1,"widgets":[{"version":1,"id":"\(id)","title":"Later","nodes":[
          {"id":"a","name":"Later","kind":{"type":"futureSource","settings":{"command":"date +%S","timeout":5}}},
          {"id":"b","name":"Mem","kind":{"type":"memory"}}]}]}
        """.utf8)
        let loaded = WidgetLibrary.decode(saved)
        let widget = try #require(loaded.widgets.first)
        guard case let .unknown(type, settings)? = widget.nodes.first?.kind else {
            Issue.record("the future node should read as unknown")
            return
        }
        #expect(type == "futureSource")
        #expect(settings == .object(["command": .string("date +%S"), "timeout": .number(5)]))
        let rewritten = WidgetLibrary.decode(try loaded.encoded())
        #expect(rewritten == loaded)
    }

    @Test("A field this version doesn't know is ignored, and one it expects but lacks takes its default")
    func fieldsAreTolerant() {
        let json = JSONValue.object(["direction": .string("upload"), "futureField": .bool(true)])
        #expect(JSONValue.settings(json, defaults: NetworkSettings()) == NetworkSettings(direction: .upload))
        #expect(JSONValue.settings(.object([:]), defaults: DelaySettings()) == DelaySettings())
        #expect(JSONValue.settings(nil, defaults: DelaySettings(seconds: 9)) == DelaySettings(seconds: 9))
        // A value of the wrong type gives the defaults back rather than breaking the widget.
        #expect(JSONValue.settings(.object(["seconds": .string("soon")]), defaults: DelaySettings()) == DelaySettings())
    }

    @Test("A widget from a newer format is left alone, not dropped on the next save")
    func newerWidgetIsPreserved() throws {
        let newer = Data("""
        {"version":1,"widgets":[
          {"version":2,"id":"\(UUID().uuidString)","title":"From the future","graph":{"nodes":[]}},
          {"version":1,"id":"\(UUID().uuidString)","title":"Mine"}]}
        """.utf8)
        let loaded = WidgetLibrary.decode(newer)
        #expect(loaded.widgets.map(\.title) == ["Mine"])
        #expect(loaded.unreadable.count == 1)
        let again = WidgetLibrary.decode(try loaded.encoded())
        #expect(again.unreadable == loaded.unreadable)
        #expect(again.widgets.map(\.title) == ["Mine"])
    }

    @Test("An entry that isn't a widget at all is kept too")
    func brokenEntryIsPreserved() throws {
        let broken = Data(#"{"version":1,"widgets":[{"title":"No id"},{"id":"not-a-uuid","title":"Bad id"}]}"#.utf8)
        let loaded = WidgetLibrary.decode(broken)
        #expect(loaded.widgets.isEmpty)
        #expect(loaded.unreadable.count == 2)
    }

    @Test("A file that can't be read is a read-only library, never an empty one that a save would write over")
    func garbage() {
        let library = WidgetLibrary.decode(Data("nonsense".utf8))
        #expect(library.widgets.isEmpty)
        #expect(library.readOnlyReason == .unreadable)
        #expect(library.isReadOnly)
    }

    @Test("A library file of a later format is read as far as it can be, and is read-only")
    func newerFile() {
        let file = Data("""
        {"version":2,"widgets":[{"version":1,"id":"\(UUID().uuidString)","title":"Mine"}]}
        """.utf8)
        let library = WidgetLibrary.decode(file)
        #expect(library.readOnlyReason == .newerFormat(2))
        #expect(library.widgets.map(\.title) == ["Mine"])
    }

    @Test("A save never overwrites a library that is read-only")
    func storeRefusesReadOnly() throws {
        let name = "WidgetDefinitionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let later = Data(#"{"version":2,"widgets":[{"version":2,"id":"x","title":"Later","graph":[]}]}"#.utf8)
        defaults.set(later, forKey: DefaultsWidgetStore.key)
        let store = DefaultsWidgetStore(defaults: defaults)
        var library = store.load()
        library.widgets.append(WidgetDefinition(title: "New"))
        store.save(library)
        #expect(defaults.data(forKey: DefaultsWidgetStore.key) == later)
        defaults.set(Data("nonsense".utf8), forKey: DefaultsWidgetStore.key)
        store.save(WidgetLibrary(widgets: [WidgetDefinition(title: "New")], readOnlyReason: .unreadable))
        #expect(defaults.data(forKey: DefaultsWidgetStore.key) == Data("nonsense".utf8))
    }

    @Test("A version that isn't a plain whole number never traps; the entry is kept as from a later format", arguments: [
        "1e300", "1.5", "-1", "3000000000", "2",
    ])
    func oddVersions(version: String) {
        let file = Data(#"{"version":1,"widgets":[{"version":\#(version),"id":"\#(UUID().uuidString)","title":"Odd"}]}"#.utf8)
        let library = WidgetLibrary.decode(file)
        #expect(library.widgets.isEmpty)
        #expect(library.unreadable.count == 1)
        #expect(library.readOnlyReason == nil)
    }

    @Test("Fields a later version added are kept at every level when a widget is saved again")
    func unknownFieldsSurvive() throws {
        let id = UUID().uuidString
        let saved = Data("""
        {"version":1,"widgets":[{"version":1,"id":"\(id)","title":"W","futureWidget":{"a":1},"nodes":[
          {"id":"g","name":"Graph","futureNode":true,"kind":{"type":"graph","futureKind":"k","settings":{"sampleCount":10,"futureSetting":[1,2]}}},
          {"id":"m","name":"Menu","kind":{"type":"menu","settings":{"entries":[
            {"id":"e","title":"Go","futureEntry":"x","action":{"kind":"openURL","target":"https://example.com","futureAction":7}}]}}}]}]}
        """.utf8)
        var library = WidgetLibrary.decode(saved)
        // Edit something the editor can edit, then save.
        library.widgets[0].title = "Renamed"
        library.widgets[0].nodes[0].name = "Chart"
        let json = try #require(try? JSONDecoder().decode(JSONValue.self, from: library.encoded()))
        guard case let .object(file) = json, case let .array(widgets)? = file["widgets"], case let .object(widget)? = widgets.first,
              case let .array(nodes)? = widget["nodes"], case let .object(graph) = nodes[0], case let .object(menu) = nodes[1]
        else {
            Issue.record("the saved file has an unexpected shape")
            return
        }
        #expect(widget["title"] == .string("Renamed"))
        #expect(widget["futureWidget"] == .object(["a": .number(1)]))
        #expect(graph["name"] == .string("Chart"))
        #expect(graph["futureNode"] == .bool(true))
        guard case let .object(kind)? = graph["kind"], case let .object(settings)? = kind["settings"] else {
            Issue.record("the graph has no kind")
            return
        }
        #expect(kind["futureKind"] == .string("k"))
        #expect(settings["futureSetting"] == .array([.number(1), .number(2)]))
        #expect(settings["sampleCount"] == .number(10))
        guard case let .object(menuKind)? = menu["kind"], case let .object(menuSettings)? = menuKind["settings"],
              case let .array(entries)? = menuSettings["entries"], case let .object(entry)? = entries.first,
              case let .object(action)? = entry["action"]
        else {
            Issue.record("the menu has no entries")
            return
        }
        #expect(entry["futureEntry"] == .string("x"))
        #expect(action["futureAction"] == .number(7))
    }

    @Test("A field the editor clears isn't brought back from what was read")
    func clearedFieldStaysCleared() throws {
        let saved = Data("""
        {"version":1,"widgets":[{"version":1,"id":"\(UUID().uuidString)","title":"W","nodes":[
          {"id":"t","name":"T","gate":"g","kind":{"type":"graph","settings":{"maximum":5}}}]}]}
        """.utf8)
        var library = WidgetLibrary.decode(saved)
        library.widgets[0].nodes[0].gate = nil
        library.widgets[0].nodes[0].kind = .graph(GraphSettings(sampleCount: 30, maximum: nil))
        let text = String(decoding: try library.encoded(), as: UTF8.self)
        #expect(!text.contains("gate"))
        #expect(!text.contains("maximum"))
    }

    @Test("Every kind in the editor has a category and a name that match its saved type")
    func categories() {
        for kind in NodeKind.sourceChoices { #expect(kind.category == .source) }
        for kind in NodeKind.logicChoices { #expect(kind.category == .logic) }
        for kind in NodeKind.outputChoices { #expect(kind.category == .output) }
        #expect(NodeKind.unknown(type: "cpu", settings: nil).category == .unknown)
    }

    @Test("A widget's item is named by its id, which a rename never changes")
    func itemIdentifier() {
        var widget = WidgetDefinition(title: "A")
        let before = widget.itemIdentifier
        widget.title = "B"
        #expect(widget.itemIdentifier == before)
        #expect(before == "Rebrab.Widget.\(widget.id.uuidString)")
        // The legacy composite icon's name migrates by a "Rebrab widget" label prefix; a widget's must not.
        #expect(!before.hasPrefix("Rebrab widget"))
    }
}
