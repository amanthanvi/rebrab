//
//  FinishedReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import WidgetsCore

@MainActor
private final class LastShown: WidgetItemPublishing {
    var items: [UUID: WidgetPresentation] = [:]
    func apply(_ presentation: WidgetPresentation, for widget: WidgetDefinition) { items[widget.id] = presentation }
    func remove(widget: WidgetDefinition, permanently _: Bool) { items[widget.id] = nil }
}

@MainActor
private final class NoReadings: ReadingsProviding {
    func read(needs _: SourceNeeds, now _: Date) -> SourceReadings { SourceReadings() }
    func stop() { /* Nothing is held. */ }
}

private final class Library: WidgetLibraryStoring {
    let widgets: [WidgetDefinition]
    init(_ widgets: [WidgetDefinition]) { self.widgets = widgets }
    func load() -> WidgetLibrary { WidgetLibrary(widgets: widgets) }
    func save(_: WidgetLibrary) { /* Not kept. */ }
}

@MainActor
@Suite("Reads that end together are shown in one pass, and a step that goes lets go of its value", .timeLimit(.minutes(5)))
struct FinishedReadTests {
    /// Every item's picture. Which one it is changes on demand.
    private final class Pictures: Sendable {
        let version = Mutex(UInt8(1))
        func all() -> [String: Data] {
            let version = version.withLock { $0 }
            return Dictionary(uniqueKeysWithValues: (0 ..< 40).map { ("item:\($0)", Data([UInt8($0), version])) })
        }
    }

    private func picture(_ items: Range<Int>) -> WidgetDefinition {
        WidgetDefinition(title: "P\(items)", nodes: items.flatMap { item in [
            WidgetNode(id: "s\(item)", name: "S", kind: .itemImage(ItemImageSettings(itemIdentifier: "item:\(item)"))),
            WidgetNode(id: "o\(item)", name: "O", kind: .icon(IconSettings(content: .image)), inputs: ["s\(item)"]),
        ] })
    }

    private func sources(_ pictures: Pictures = Pictures()) -> ExternalSources {
        ExternalSources(networkSwitch: { false }, itemImages: { pictures.all() }, hostSuite: nil)
    }

    /// Waits for what must happen, however long the machine takes. The suite's time limit ends a wait for what never does.
    private func wait(until condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// Returns when everything that was in line for the main actor has run.
    private func turn() async {
        await Task { @MainActor in }.value
    }

    @Test("New values that come in one turn are announced once, and a stop before that silences them")
    func announcement() async {
        let sources = sources()
        var told = 0
        sources.onNewValue = { told += 1 }
        for _ in 0 ..< 40 { sources.announce() }
        #expect(told == 0, "the reads in line behind these come first")
        await turn()
        #expect(told == 1)
        sources.announce()
        await turn()
        #expect(told == 2)
        sources.announce()
        sources.stopAll()
        await turn()
        #expect(told == 2)
        // A value that comes right after a stop is news again, and is told once.
        sources.announce()
        sources.stopAll()
        sources.announce()
        await turn()
        #expect(told == 3)
    }

    @Test("A read that ends arms the timer, and its value is announced after that if it is new")
    func endedReads() async throws {
        enum Event { case armed, told }
        let sources = sources()
        defer { sources.stopAll() }
        var events: [Event] = []
        sources.onNewValue = { events.append(.told) }
        sources.onScheduleChange = { events.append(.armed) }
        let widget = picture(0 ..< 4)
        let start = Date()
        _ = sources.values(for: widget, now: start)
        try await wait { sources.heldValueCount == 4 }
        await turn()
        #expect(events.first == .armed, "an announcement waits for the reads in line, so it never comes first")
        #expect(events.count { $0 == .armed } == 4)
        #expect(events.last == .told, "nothing that ended is left unannounced")
        // The same pictures again: nothing new to tell, and the timer is still armed after each.
        events = []
        _ = sources.values(for: widget, now: start.addingTimeInterval(2))
        try await wait { events.count >= 4 }
        await turn()
        #expect(events == [.armed, .armed, .armed, .armed])
    }

    @Test("Values show as soon as their reads end, without waiting for a beat, at the start and after the items were hidden")
    func showsAtOnce() async throws {
        let pictures = Pictures()
        let sources = sources(pictures)
        let widgets = (0 ..< 5).map { picture($0 * 8 ..< $0 * 8 + 8) }
        let shown = LastShown()
        let engine = WidgetEngine(store: Library(widgets), publisher: shown, readings: NoReadings(), external: sources)
        func shows(_ version: UInt8) -> Bool {
            zip(widgets, 0...).allSatisfy { widget, index in
                shown.items[widget.id]?.parts == (index * 8 ..< index * 8 + 8).map { .image(Data([UInt8($0), version])) }
            }
        }
        engine.start()
        defer { engine.stop() }
        try await wait { sources.heldValueCount == 40 }
        await turn()
        #expect(shows(1))
        engine.setHidden(true)
        #expect(sources.heldValueCount == 0)
        pictures.version.withLock { $0 = 2 }
        engine.setHidden(false)
        try await wait { sources.heldValueCount == 40 }
        await turn()
        #expect(shows(2))
    }

    @Test("A step that is removed, unwired or turned into another kind lets go of its value, and no other widget's is touched")
    func removedStepsLetGo() async throws {
        let sources = sources()
        defer { sources.stopAll() }
        var widget = picture(0 ..< 4)
        let other = picture(4 ..< 6)
        let start = Date()
        func look(_ widget: WidgetDefinition) -> [String: FlowValue] { sources.values(for: widget, now: start) }
        _ = look(widget)
        _ = look(other)
        try await wait { sources.heldValueCount == 6 }
        #expect(look(widget).count == 4)
        widget = widget.removingNode("s0")
        #expect(look(widget).count == 3 && sources.heldValueCount == 5)
        // Not read by any output any more.
        widget.nodes.removeAll { $0.id == "o1" }
        #expect(look(widget).count == 2 && sources.heldValueCount == 4)
        // The same id, another kind of step.
        if let index = widget.nodes.firstIndex(where: { $0.id == "s2" }) { widget.nodes[index].kind = .cpu }
        _ = look(widget)
        #expect(look(widget).count == 1 && sources.heldValueCount == 3)
        // Another item: the old picture goes at once.
        if let index = widget.nodes.firstIndex(where: { $0.id == "s3" }) { widget.nodes[index].kind = .itemImage(ItemImageSettings(itemIdentifier: "item:9")) }
        #expect(look(widget).isEmpty && sources.heldValueCount == 2)
        try await wait { sources.heldValueCount >= 3 }
        #expect(look(widget)["s3"] == .image(Data([9, 1])))
        sources.forget(widgetID: widget.id)
        #expect(sources.heldValueCount == 2)
        #expect(look(other).count == 2)
    }
}
