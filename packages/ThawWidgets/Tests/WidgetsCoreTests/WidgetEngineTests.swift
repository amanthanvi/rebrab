//
//  WidgetEngineTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import WidgetsCore

@MainActor
private final class FakePublisher: WidgetItemPublishing {
    struct Call: Equatable {
        var widget: UUID
        var presentation: WidgetPresentation?
    }

    var calls: [Call] = []
    var items: [UUID: WidgetPresentation] = [:]
    var permanentRemovals: [UUID] = []

    func apply(_ presentation: WidgetPresentation, for widget: WidgetDefinition) {
        calls.append(Call(widget: widget.id, presentation: presentation))
        items[widget.id] = presentation
    }

    func remove(widget: WidgetDefinition, permanently: Bool) {
        calls.append(Call(widget: widget.id, presentation: nil))
        items[widget.id] = nil
        if permanently { permanentRemovals.append(widget.id) }
    }
}

@MainActor
private final class FakeReadings: ReadingsProviding {
    var readings = SourceReadings()
    var asked: [SourceNeeds] = []
    var stops = 0

    func read(needs: SourceNeeds, now _: Date) -> SourceReadings {
        asked.append(needs)
        return readings
    }

    func stop() { stops += 1 }
}

@MainActor
private final class FakeExternal: ExternalValuesProviding {
    var forgotten: [UUID] = []
    var stoppedAll = 0
    var onNewValue: (@MainActor () -> Void)?
    var onScheduleChange: (@MainActor () -> Void)?
    var earliestDue: Date?
    var asked = 0
    var whenAsked: (() -> Void)?
    func values(for _: WidgetDefinition, now _: Date) -> [String: FlowValue] {
        asked += 1
        whenAsked?()
        return [:]
    }

    func forget(widgetID: UUID) { forgotten.append(widgetID) }
    var nowPlayingFields: [Set<NowPlayingReport.Field>] = []
    func setNowPlayingFields(_ fields: Set<NowPlayingReport.Field>) { nowPlayingFields.append(fields) }
    func stopAll() { stoppedAll += 1 }
}

private final class MemoryStore: WidgetLibraryStoring {
    var library = WidgetLibrary()
    func load() -> WidgetLibrary { library }
    func save(_ library: WidgetLibrary) { self.library = library }
}

@MainActor
@Suite("The engine runs the widgets, lists the inactive ones and keeps them across a relaunch")
struct WidgetEngineTests {
    private let now = Date(timeIntervalSinceReferenceDate: 5000)

    private struct Rig {
        let engine: WidgetEngine
        let publisher: FakePublisher
        let readings: FakeReadings
        let external: FakeExternal
        let store: MemoryStore
    }

    private func rig(store: MemoryStore = MemoryStore(), offersNowPlaying: Bool = true) -> Rig {
        let publisher = FakePublisher()
        let readings = FakeReadings()
        let external = FakeExternal()
        let engine = WidgetEngine(store: store, publisher: publisher, readings: readings, external: external, offersNowPlaying: offersNowPlaying)
        return Rig(engine: engine, publisher: publisher, readings: readings, external: external, store: store)
    }

    private func wifiOff(_ title: String = "Wi-Fi off") -> WidgetDefinition {
        WidgetDefinition(title: title, nodes: [
            WidgetNode(id: "w", name: "Wi-Fi", kind: .wifi(WiFiSettings())),
            WidgetNode(id: "o", name: "Off", kind: .onOff(OnOffSettings(test: .isFalse)), inputs: ["w"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "Wi-Fi off")), gate: "o"),
        ])
    }

    private func memoryGraph() -> WidgetDefinition {
        WidgetDefinition(title: "Memory", nodes: [
            WidgetNode(id: "m", name: "Memory", kind: .memory),
            WidgetNode(id: "g", name: "Graph", kind: .graph(GraphSettings()), inputs: ["m"]),
        ])
    }

    private func nowPlayingWidget(_ field: NowPlayingSettings.Field, title: String = "Playing", reaches: Bool = true) -> WidgetDefinition {
        WidgetDefinition(title: title, nodes: [
            WidgetNode(id: "n", name: "Now", kind: .nowPlaying(NowPlayingSettings(field: field))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "x")), inputs: reaches ? ["n"] : []),
        ])
    }

    @Test("An unavailable Now playing step survives a relaunch without asking the host for a file")
    func dormantNowPlaying() {
        let rig = rig(offersNowPlaying: false)
        let widget = nowPlayingWidget(.artist)
        rig.engine.start(now: now)
        rig.engine.save(widget, now: now)
        rig.engine.stop()
        rig.engine.start(now: now)
        #expect(rig.engine.widgets == [widget])
        #expect(rig.external.nowPlayingFields.isEmpty, "An unavailable source never subscribes, even to an empty field set")
    }

    @Test("The Now playing fields are the union over enabled widgets' reachable steps, told on every tick")
    func nowPlayingFieldsAreTheUnion() {
        let rig = rig()
        rig.engine.start(now: now)
        #expect(rig.external.nowPlayingFields.last == [], "Nothing needs it yet")
        rig.engine.save(nowPlayingWidget(.title), now: now)
        #expect(rig.external.nowPlayingFields.last == [.title])
        rig.engine.save(nowPlayingWidget(.artist, title: "Artist"), now: now)
        #expect(rig.external.nowPlayingFields.last == [.title, .artist])
        rig.engine.save(nowPlayingWidget(.isPlaying, title: "Flag", reaches: false), now: now)
        #expect(rig.external.nowPlayingFields.last == [.title, .artist], "A step no output reaches is not asked for")
    }

    @Test("Disabling or deleting the last widget with the step lets go, before the early return for no widgets")
    func lastNowPlayingWidgetLetsGo() {
        let rig = rig()
        rig.engine.start(now: now)
        let widget = nowPlayingWidget(.title)
        rig.engine.save(widget, now: now)
        rig.engine.setEnabled(false, widgetID: widget.id, now: now)
        #expect(rig.engine.activeWidgets.isEmpty)
        #expect(rig.external.nowPlayingFields.last == [], "The only widget disabled: the union is empty")
        rig.engine.setEnabled(true, widgetID: widget.id, now: now)
        #expect(rig.external.nowPlayingFields.last == [.title])
        rig.engine.delete(widgetID: widget.id, now: now)
        #expect(rig.external.nowPlayingFields.last == [], "Deleted: empty again")
    }

    @Test("Hiding the items keeps the fields, and stopping the engine says nothing")
    func hidingAndStoppingSendNothing() {
        let rig = rig()
        rig.engine.start(now: now)
        rig.engine.save(nowPlayingWidget(.title), now: now)
        rig.engine.setHidden(true, now: now)
        #expect(rig.external.nowPlayingFields.last == [.title], "A hidden item still counts")
        // And the union is still told while hidden: a step added then counts, and one removed then lets go.
        let artist = nowPlayingWidget(.artist, title: "Artist")
        rig.engine.save(artist, now: now)
        #expect(rig.external.nowPlayingFields.last == [.title, .artist], "Told while hidden")
        rig.engine.delete(widgetID: artist.id, now: now)
        #expect(rig.external.nowPlayingFields.last == [.title])
        let told = rig.external.nowPlayingFields.count
        rig.engine.stop()
        #expect(rig.external.nowPlayingFields.count == told, "stop() tells the source nothing")
        #expect(rig.external.stoppedAll >= 1)
    }

    @Test("A saved widget is on the bar, and the Wi-Fi off one is absent while Wi-Fi is on")
    func savedWidgetsAppear() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4, wifiIsOn: true)
        rig.engine.start(now: now)
        let graph = memoryGraph()
        let off = wifiOff()
        #expect(rig.engine.save(graph, now: now).isEmpty)
        #expect(rig.engine.save(off, now: now).isEmpty)
        #expect(rig.publisher.items[graph.id]?.isVisible == true)
        #expect(rig.publisher.items[off.id]?.isVisible == false)
        // Wi-Fi goes off: the widget appears on the next tick; the memory graph keeps drawing.
        rig.readings.readings = SourceReadings(memory: 0.5, wifiIsOn: false)
        rig.engine.tick(now: now.addingTimeInterval(1))
        #expect(rig.publisher.items[off.id]?.parts == [.text("Wi-Fi off")])
        #expect(rig.publisher.items[graph.id]?.parts == [.graph([0.4, 0.5])])
    }

    @Test("Only the readings the enabled widgets need are asked for")
    func readsOnlyWhatIsNeeded() {
        let rig = rig()
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        #expect(rig.readings.asked.last == .memory)
        var disabled = wifiOff()
        disabled.isEnabled = false
        rig.engine.save(disabled, now: now)
        #expect(rig.readings.asked.last == .memory)
    }

    @Test("An unchanged presentation isn't handed to the bar again")
    func unchangedIsNotRepublished() {
        let rig = rig()
        rig.readings.readings = SourceReadings(wifiIsOn: true)
        rig.engine.start(now: now)
        rig.engine.save(wifiOff(), now: now)
        let count = rig.publisher.calls.count
        rig.engine.tick(now: now.addingTimeInterval(1))
        rig.engine.tick(now: now.addingTimeInterval(2))
        #expect(rig.publisher.calls.count == count)
    }

    @Test("Disabling takes the item off the bar and lists the widget as inactive; enabling brings it back")
    func disableAndEnable() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        let graph = memoryGraph()
        rig.engine.save(graph, now: now)
        rig.engine.setEnabled(false, widgetID: graph.id, now: now)
        #expect(rig.publisher.items[graph.id] == nil)
        #expect(rig.engine.inactiveWidgets.map(\.title) == ["Memory"])
        #expect(rig.engine.activeWidgets.isEmpty)
        #expect(rig.external.forgotten == [graph.id])
        rig.engine.setEnabled(true, widgetID: graph.id, now: now)
        #expect(rig.publisher.items[graph.id]?.isVisible == true)
        #expect(rig.engine.inactiveWidgets.isEmpty)
    }

    @Test("A widget saved disabled never reaches the bar")
    func disabledNeverPublished() {
        let rig = rig()
        rig.engine.start(now: now)
        var graph = memoryGraph()
        graph.isEnabled = false
        rig.engine.save(graph, now: now)
        #expect(rig.publisher.calls.isEmpty)
        #expect(rig.engine.inactiveWidgets.count == 1)
    }

    @Test("Deleting removes the item and the widget, and the deletion is saved")
    func deleteWidget() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        let graph = memoryGraph()
        rig.engine.save(graph, now: now)
        rig.engine.delete(widgetID: graph.id, now: now)
        #expect(rig.publisher.items[graph.id] == nil)
        #expect(rig.engine.widgets.isEmpty)
        #expect(rig.store.library.widgets.isEmpty)
    }

    @Test("A relaunch brings the enabled widgets back and keeps the disabled ones listed")
    func survivesRelaunch() {
        let store = MemoryStore()
        let first = rig(store: store)
        first.readings.readings = SourceReadings(memory: 0.4)
        first.engine.start(now: now)
        let graph = memoryGraph()
        var parked = wifiOff()
        parked.isEnabled = false
        first.engine.save(graph, now: now)
        first.engine.save(parked, now: now)
        let second = rig(store: store)
        second.readings.readings = SourceReadings(memory: 0.4)
        second.engine.start(now: now)
        #expect(second.engine.widgets == [graph, parked])
        #expect(second.publisher.items[graph.id]?.isVisible == true)
        #expect(second.publisher.items[parked.id] == nil)
        #expect(second.engine.inactiveWidgets == [parked])
    }

    @Test("A widget that can't be saved is refused with the reason, and nothing changes")
    func refusedSave() {
        let rig = rig()
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        let clash = memoryGraph()
        #expect(rig.engine.save(clash, now: now) == [.duplicateTitle])
        #expect(rig.engine.widgets.count == 1)
        #expect(rig.engine.save(WidgetDefinition(title: "Empty"), now: now) == [.noOutput])
    }

    @Test("Renaming keeps the item's identity and republishes it")
    func rename() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        var graph = memoryGraph()
        rig.engine.save(graph, now: now)
        let identifier = graph.itemIdentifier
        graph.title = "RAM"
        rig.engine.save(graph, now: now)
        #expect(rig.engine.widgets.map(\.title) == ["RAM"])
        #expect(rig.engine.widgets[0].itemIdentifier == identifier)
        #expect(rig.publisher.calls.filter { $0.widget == graph.id && $0.presentation == nil }.isEmpty)
    }

    @Test("Widgets a newer version wrote are kept through a save")
    func keepsUnreadable() throws {
        let store = MemoryStore()
        let later = JSONValue.object(["version": .number(2), "id": .string(UUID().uuidString), "title": .string("Later")])
        store.library = WidgetLibrary(widgets: [], unreadable: [later])
        let rig = rig(store: store)
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        #expect(rig.store.library.unreadable == [later])
        #expect(rig.engine.unreadableCount == 1)
    }

    @Test("The saved library goes through the module's defaults and back")
    func defaultsStore() throws {
        let name = "WidgetEngineTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DefaultsWidgetStore(defaults: defaults)
        #expect(store.load() == WidgetLibrary())
        let library = WidgetLibrary(widgets: [memoryGraph()])
        store.save(library)
        #expect(DefaultsWidgetStore(defaults: defaults).load() == library)
    }

    @Test("The editor adds a step wired to the one before it, and an output waits on a yes/no step before it")
    func addingSteps() {
        var widget = WidgetDefinition(title: "W")
        widget = widget.addingNode(.wifi(WiFiSettings())).widget
        widget = widget.addingNode(.onOff(OnOffSettings(test: .isFalse))).widget
        widget = widget.addingNode(.text(TextSettings(template: "Wi-Fi off"))).widget
        #expect(widget.nodes.map(\.name) == ["Wi-Fi", "On/off", "Text"])
        #expect(widget.nodes[1].inputs == [widget.nodes[0].id])
        #expect(widget.nodes[2].gate == widget.nodes[1].id)
        #expect(widget.nodes[2].inputs.isEmpty)
        widget = widget.addingNode(.text(TextSettings())).widget
        #expect(widget.nodes.last?.name == "Text 2")
        let removed = widget.removingNode(widget.nodes[1].id)
        #expect(removed.nodes.count == 3)
        #expect(removed.nodes.allSatisfy { $0.gate == nil })
        #expect(WidgetValidator.issues(in: removed, among: []).isEmpty)
    }

    @Test("A memory graph built step by step validates and runs")
    func buildMemoryGraph() {
        var widget = WidgetDefinition(title: "Memory")
        widget = widget.addingNode(.memory).widget
        widget = widget.addingNode(.graph(GraphSettings())).widget
        #expect(WidgetValidator.issues(in: widget, among: []).isEmpty)
        let context = FlowContext(now: now, startedAt: now, readings: SourceReadings(memory: 0.5))
        #expect(WidgetEvaluator.evaluate(widget, context: context).presentation.parts == [.graph([0.5])])
    }

    @Test("A late wake doesn't move the later beats, and a save starts the beat over")
    func beatsDoNotDrift() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        // start/save ticked at `now`: the next beat is a second on.
        #expect(rig.engine.nextBeatForTesting == now.addingTimeInterval(1))
        // The beat's tick comes 0.3 s late: the one after is still on the grid, at 2 s, not at 2.3 s.
        rig.engine.tick(now: now.addingTimeInterval(1.3))
        #expect(rig.engine.nextBeatForTesting == now.addingTimeInterval(2))
        // After falling more than half a beat behind it starts again from now.
        rig.engine.tick(now: now.addingTimeInterval(4.7))
        #expect(rig.engine.nextBeatForTesting == now.addingTimeInterval(5.7))
        // A tick made off the beat (a save) starts the beat over from that moment.
        rig.engine.tick(now: now.addingTimeInterval(5.0))
        #expect(rig.engine.nextBeatForTesting == now.addingTimeInterval(6.0))
        rig.engine.stop()
    }

    // MARK: Desktop icons

    private func iconsWidget(_ title: String) -> WidgetDefinition {
        WidgetDefinition(title: title, nodes: [
            WidgetNode(id: "t", name: "Label", kind: .text(TextSettings(template: "icons"))),
            WidgetNode(id: "m", name: "Menu", kind: .menu(MenuSettings(entries: [
                MenuEntry(id: "e", title: "Toggle", action: WidgetAction(kind: WidgetAction.desktopIcons, target: "toggle")),
            ]))),
        ])
    }

    @Test("Deleting the last widget that can show the desktop icons puts them back if it hid them")
    func deleteRestoresDesktopIcons() async throws {
        let env = FakeEnvironment()
        env.createDesktop = .bool(false)
        env.desktopIconsBackup = .absent
        let engine = WidgetEngine(
            store: MemoryStore(), publisher: FakePublisher(), readings: FakeReadings(), external: FakeExternal(), actions: env
        )
        engine.start(now: now)
        let first = iconsWidget("One")
        let second = iconsWidget("Two")
        engine.save(first, now: now)
        engine.save(second, now: now)
        engine.delete(widgetID: first.id, now: now)
        try await Task.sleep(for: .milliseconds(100))
        #expect(env.createDesktop == .bool(false), "another widget can still show them")
        engine.delete(widgetID: second.id, now: now)
        for _ in 0 ..< 100 where env.desktopIconsBackup != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(env.createDesktop == nil, "the key was missing before, and is again")
        #expect(env.desktopIconsBackup == nil)
        engine.stop()
    }

    @Test("Editing the last desktop icons entry away puts the icons back too")
    func editRestoresDesktopIcons() async throws {
        let env = FakeEnvironment()
        env.createDesktop = .bool(false)
        env.desktopIconsBackup = .raw(.integer(1))
        let engine = WidgetEngine(
            store: MemoryStore(), publisher: FakePublisher(), readings: FakeReadings(), external: FakeExternal(), actions: env
        )
        engine.start(now: now)
        var widget = iconsWidget("One")
        engine.save(widget, now: now)
        // An edit that keeps the entry changes nothing.
        widget.title = "One, renamed"
        engine.save(widget, now: now)
        try await Task.sleep(for: .milliseconds(100))
        #expect(env.createDesktop == .bool(false))
        // An edit that drops it restores what was there, with its type.
        widget.nodes.removeAll { $0.id == "m" }
        engine.save(widget, now: now)
        for _ in 0 ..< 100 where env.desktopIconsBackup != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(env.createDesktop == .integer(1))
        #expect(env.desktopIconsBackup == nil)
        engine.stop()
    }

    @Test("Deleting such a widget when the icons were never hidden by it changes nothing")
    func deleteLeavesShownIconsAlone() async throws {
        let env = FakeEnvironment()
        let engine = WidgetEngine(
            store: MemoryStore(), publisher: FakePublisher(), readings: FakeReadings(), external: FakeExternal(), actions: env
        )
        engine.start(now: now)
        let widget = iconsWidget("One")
        engine.save(widget, now: now)
        engine.delete(widgetID: widget.id, now: now)
        try await Task.sleep(for: .milliseconds(100))
        #expect(env.calls.isEmpty)
        engine.stop()
    }

    // MARK: Beats

    @Test("A finished script or page evaluates again with the last readings and reads the system's counters no more")
    func republishDoesNotRead() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        let reads = rig.readings.asked.count
        let evaluations = rig.external.asked
        rig.external.onNewValue?()
        #expect(rig.readings.asked.count == reads, "a window of a few milliseconds would spike every rate")
        #expect(rig.external.asked == evaluations + 1)
        rig.engine.stop()
    }

    @Test("A read that finishes after the engine stopped, or while the items are hidden, does nothing")
    func lateReadsAreIgnored() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        rig.engine.setHidden(true, now: now.addingTimeInterval(1))
        let evaluations = rig.external.asked
        rig.external.onNewValue?()
        #expect(rig.external.asked == evaluations)
        rig.engine.setHidden(false, now: now.addingTimeInterval(2))
        rig.engine.stop()
        let reads = rig.readings.asked.count
        let calls = rig.publisher.calls.count
        rig.engine.tick(now: now.addingTimeInterval(3))
        rig.external.onNewValue?()
        #expect(rig.readings.asked.count == reads)
        #expect(rig.external.asked == evaluations + 1)
        #expect(rig.publisher.calls.count == calls)
    }

    @Test("The timer is armed for a script's due date even when no sampled source needs a beat")
    func wakesForTheEarliestDue() {
        let rig = rig()
        rig.engine.start(now: now)
        let label = WidgetDefinition(title: "Label", nodes: [WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "hi")))])
        rig.engine.save(label, now: now)
        #expect(!rig.engine.isTimerRunning)
        rig.external.earliestDue = now.addingTimeInterval(30)
        rig.external.onScheduleChange?()
        #expect(rig.engine.isTimerRunning)
        rig.external.earliestDue = nil
        rig.external.onScheduleChange?()
        #expect(!rig.engine.isTimerRunning)
        rig.engine.stop()
    }

    @Test("A new value that starts the read the timer is armed for leaves no wake for it")
    func armsAgainAfterANewValue() {
        let rig = rig()
        rig.engine.start(now: now)
        let label = WidgetDefinition(title: "Label", nodes: [WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "hi")))])
        rig.engine.save(label, now: now)
        rig.external.earliestDue = now.addingTimeInterval(30)
        rig.external.onScheduleChange?()
        #expect(rig.engine.isTimerRunning)
        // Evaluating starts it, so nothing is due until it ends.
        rig.external.whenAsked = { rig.external.earliestDue = nil }
        rig.external.onNewValue?()
        #expect(!rig.engine.isTimerRunning)
        rig.engine.stop()
    }

    // MARK: Energy

    @Test("A widget that never changes needs no timer; one that reads the system needs one at its pace")
    func timerFollowsNeed() {
        let rig = rig()
        rig.engine.start(now: now)
        let label = WidgetDefinition(title: "Label", nodes: [WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "hi")))])
        rig.engine.save(label, now: now)
        #expect(rig.engine.requiredInterval == nil)
        #expect(!rig.engine.isTimerRunning)
        rig.engine.save(memoryGraph(), now: now)
        #expect(rig.engine.requiredInterval == 1)
        #expect(rig.engine.isTimerRunning)
        rig.engine.delete(widgetID: label.id, now: now)
        rig.engine.setEnabled(false, widgetID: rig.engine.widgets[0].id, now: now)
        #expect(!rig.engine.isTimerRunning)
        rig.engine.stop()
    }

    @Test("The fastest step sets the pace, and a step no output reaches sets none")
    func intervalIsTheFastestReachedStep() {
        func widget(_ nodes: [WidgetNode]) -> WidgetDefinition { WidgetDefinition(title: "W", nodes: nodes) }
        let text = WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["a"])
        let slow = widget([WidgetNode(id: "a", name: "A", kind: .wifi(WiFiSettings())), text])
        #expect(slow.refreshInterval == 2)
        let fast = widget([WidgetNode(id: "a", name: "A", kind: .wifi(WiFiSettings())), WidgetNode(id: "b", name: "B", kind: .cpu), text])
        // The CPU step is wired to nothing an output reads: it neither sets the pace nor gets read.
        #expect(fast.refreshInterval == 2)
        #expect(fast.sourceNeeds == .wifi)
        #expect(fast.reachableNodeIDs == ["a"])
        let wired = widget([WidgetNode(id: "a", name: "A", kind: .cpu), text])
        #expect(wired.refreshInterval == 1)
        let random = widget([WidgetNode(id: "a", name: "A", kind: .random(RandomSettings(intervalSeconds: 30))), text])
        #expect(random.refreshInterval == 30)
        // A timer changes its value once an interval, so it sets a slow pace of its own.
        let timer = widget([WidgetNode(id: "a", name: "A", kind: .timer(TimerSettings(intervalSeconds: 30))), text])
        #expect(timer.refreshInterval == 30)
    }

    @Test("A gate, a menu entry's input and a variable a template names all count as reached")
    func reachThroughGatesMenusAndVariables() {
        let widget = WidgetDefinition(title: "W", nodes: [
            WidgetNode(id: "wifi", name: "Wi-Fi", kind: .wifi(WiFiSettings())),
            WidgetNode(id: "off", name: "Off", kind: .onOff(OnOffSettings(test: .isFalse)), inputs: ["wifi"]),
            WidgetNode(id: "bat", name: "Battery", kind: .battery(BatterySettings())),
            WidgetNode(id: "var", name: "Var", kind: .variable(VariableSettings(variableName: "mood")), inputs: ["bat"]),
            WidgetNode(id: "cpu", name: "CPU", kind: .cpu),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{mood}")), gate: "off"),
            WidgetNode(id: "m", name: "M", kind: .menu(MenuSettings(entries: [MenuEntry(id: "e", title: "x", input: "cpu")]))),
        ])
        #expect(widget.reachableNodeIDs == ["wifi", "off", "bat", "var", "cpu"])
        #expect(widget.sourceNeeds == [.wifi, .battery, .cpu])
    }

    @Test("While Rebrab hides the module's items nothing runs: no timer, no readings, no reads")
    func hiddenStopsEverything() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        #expect(rig.engine.isTimerRunning)
        let asked = rig.readings.asked.count
        rig.engine.setHidden(true, now: now.addingTimeInterval(1))
        #expect(!rig.engine.isTimerRunning)
        #expect(rig.engine.requiredInterval == nil)
        #expect(rig.readings.asked.count == asked)
        #expect(rig.readings.stops > 0)
        #expect(rig.external.stoppedAll > 0)
        rig.engine.tick(now: now.addingTimeInterval(2))
        #expect(rig.readings.asked.count == asked)
        rig.engine.setHidden(false, now: now.addingTimeInterval(3))
        #expect(rig.engine.isTimerRunning)
        #expect(rig.readings.asked.count == asked + 1)
        rig.engine.stop()
    }

    @Test("A module that starts hidden reads nothing")
    func startsHidden() {
        let store = MemoryStore()
        store.library = WidgetLibrary(widgets: [memoryGraph()])
        let rig = rig(store: store)
        rig.engine.setHidden(true, now: now)
        rig.engine.start(now: now)
        #expect(rig.readings.asked.isEmpty)
        #expect(!rig.engine.isTimerRunning)
    }

    // MARK: Lifetimes

    @Test("Stopping the engine stops the timer, the readings and the reads")
    func stopStops() {
        let rig = rig()
        rig.engine.start(now: now)
        rig.engine.save(memoryGraph(), now: now)
        rig.engine.stop()
        #expect(!rig.engine.isTimerRunning)
        #expect(rig.readings.stops > 0)
        #expect(rig.external.stoppedAll > 0)
    }

    // MARK: Delete, disable and a library that can't be changed

    @Test("Deleting a widget removes its item for good; disabling it doesn't")
    func permanentOnlyOnDelete() {
        let rig = rig()
        rig.readings.readings = SourceReadings(memory: 0.4)
        rig.engine.start(now: now)
        let graph = memoryGraph()
        rig.engine.save(graph, now: now)
        rig.engine.setEnabled(false, widgetID: graph.id, now: now)
        #expect(rig.publisher.permanentRemovals.isEmpty)
        rig.engine.delete(widgetID: graph.id, now: now)
        #expect(rig.publisher.permanentRemovals == [graph.id])
    }

    @Test("Deleting a widget that was switched off still clears what the system saved for its item")
    func deleteInactive() {
        let rig = rig()
        rig.engine.start(now: now)
        var parked = memoryGraph()
        parked.isEnabled = false
        rig.engine.save(parked, now: now)
        rig.engine.delete(widgetID: parked.id, now: now)
        #expect(rig.publisher.permanentRemovals == [parked.id])
    }

    @Test("A library from a later format can't be changed from here, and says why")
    func readOnlyEngine() {
        let store = MemoryStore()
        store.library = WidgetLibrary(widgets: [memoryGraph()], readOnlyReason: .newerFormat(3))
        let rig = rig(store: store)
        rig.engine.start(now: now)
        #expect(rig.engine.readOnlyReason == .newerFormat(3))
        #expect(rig.engine.save(wifiOff(), now: now) == [.libraryIsReadOnly])
        let id = rig.engine.widgets[0].id
        rig.engine.setEnabled(false, widgetID: id, now: now)
        rig.engine.delete(widgetID: id, now: now)
        #expect(rig.engine.widgets.count == 1)
        #expect(rig.engine.widgets[0].isEnabled)
        #expect(rig.publisher.permanentRemovals.isEmpty)
    }
}
