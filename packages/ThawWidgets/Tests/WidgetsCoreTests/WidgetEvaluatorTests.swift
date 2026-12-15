//
//  WidgetEvaluatorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import WidgetsCore

@Suite("The decision model: what a widget shows for the readings and the clock")
struct WidgetEvaluatorTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1000)

    private func context(
        _ readings: SourceReadings = SourceReadings(), at offset: TimeInterval = 0, external: [String: FlowValue] = [:]
    ) -> FlowContext {
        FlowContext(now: t0.addingTimeInterval(offset), startedAt: t0, readings: readings, external: external)
    }

    /// Memory → graph.
    private var memoryGraph: WidgetDefinition {
        WidgetDefinition(title: "Memory", nodes: [
            WidgetNode(id: "mem", name: "Memory", kind: .memory),
            WidgetNode(id: "graph", name: "Graph", kind: .graph(GraphSettings(sampleCount: 5)), inputs: ["mem"]),
        ])
    }

    /// Wi-Fi power → is off → "Wi-Fi off" text and a drop-down, both only while off.
    private var wifiOff: WidgetDefinition {
        WidgetDefinition(title: "Wi-Fi off", nodes: [
            WidgetNode(id: "wifi", name: "Wi-Fi", kind: .wifi(WiFiSettings(field: .isOn))),
            WidgetNode(id: "off", name: "Is off", kind: .onOff(OnOffSettings(test: .isFalse)), inputs: ["wifi"]),
            WidgetNode(id: "text", name: "Label", kind: .text(TextSettings(template: "Wi-Fi off")), gate: "off"),
            WidgetNode(id: "menu", name: "Menu", kind: .menu(MenuSettings(entries: [
                MenuEntry(id: "e", title: "Open Network Settings…", action: .openURL("x-apple.systempreferences:com.apple.Network-Settings.extension")),
            ])), gate: "off"),
        ])
    }

    // MARK: The two widgets the slice is checked with

    @Test("A memory graph draws its recent readings as a share of the whole")
    func memoryGraphDraws() {
        var state = FlowState()
        var last: WidgetPresentation?
        for (index, used) in [0.2, 0.4, 0.6].enumerated() {
            let result = WidgetEvaluator.evaluate(memoryGraph, context: context(SourceReadings(memory: used), at: Double(index)), state: state)
            state = result.state
            last = result.presentation
        }
        #expect(last?.parts == [.graph([0.2, 0.4, 0.6])])
        #expect(last?.isVisible == true)
    }

    @Test("The graph keeps only its latest points")
    func graphTrims() {
        var state = FlowState()
        var last = WidgetPresentation()
        for index in 0 ..< 8 {
            let result = WidgetEvaluator.evaluate(memoryGraph, context: context(SourceReadings(memory: Double(index) / 10), at: Double(index)), state: state)
            state = result.state
            last = result.presentation
        }
        #expect(last.parts == [.graph([0.3, 0.4, 0.5, 0.6, 0.7])])
    }

    @Test("An evaluation a moment after the last one adds no point")
    func graphIgnoresRapidReevaluation() {
        let first = WidgetEvaluator.evaluate(memoryGraph, context: context(SourceReadings(memory: 0.2)))
        let soon = WidgetEvaluator.evaluate(memoryGraph, context: context(SourceReadings(memory: 0.9), at: 0.1), state: first.state)
        #expect(soon.presentation.parts == [.graph([0.2])])
        let later = WidgetEvaluator.evaluate(memoryGraph, context: context(SourceReadings(memory: 0.9), at: 1), state: soon.state)
        #expect(later.presentation.parts == [.graph([0.2, 0.9])])
    }

    @Test("A graph with no reading yet draws nothing, so the item stays off the bar")
    func graphWithoutReading() {
        let result = WidgetEvaluator.evaluate(memoryGraph, context: context())
        #expect(result.presentation.parts.isEmpty)
        #expect(!result.presentation.isVisible)
    }

    @Test("A graph of a non-percentage reading scales to its largest recent value")
    func graphAutoscales() {
        let widget = WidgetDefinition(title: "Net", nodes: [
            WidgetNode(id: "net", name: "Net", kind: .network(NetworkSettings(direction: .download))),
            WidgetNode(id: "g", name: "Graph", kind: .graph(GraphSettings()), inputs: ["net"]),
        ])
        var state = FlowState()
        var last = WidgetPresentation()
        for (index, rate) in [1000.0, 4000, 2000].enumerated() {
            let result = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(networkDownload: rate), at: Double(index)), state: state)
            state = result.state
            last = result.presentation
        }
        #expect(last.parts == [.graph([0.25, 1, 0.5])])
    }

    @Test("The Wi-Fi off widget is absent while Wi-Fi is on")
    func wifiOnHidesWidget() {
        let result = WidgetEvaluator.evaluate(wifiOff, context: context(SourceReadings(wifiIsOn: true)))
        #expect(result.presentation.parts.isEmpty)
        #expect(result.presentation.menu.isEmpty)
        #expect(!result.presentation.isVisible)
    }

    @Test("The Wi-Fi off widget appears with its text and drop-down once Wi-Fi is off")
    func wifiOffShowsWidget() {
        let result = WidgetEvaluator.evaluate(wifiOff, context: context(SourceReadings(wifiIsOn: false)))
        #expect(result.presentation.parts == [.text("Wi-Fi off")])
        #expect(result.presentation.menu.map(\.title) == ["Open Network Settings…"])
        #expect(result.presentation.menu.first?.action == .openURL("x-apple.systempreferences:com.apple.Network-Settings.extension"))
        #expect(result.presentation.isVisible)
    }

    @Test("A Mac with no Wi-Fi hardware doesn't have Wi-Fi switched off")
    func noWifiHardwareIsNotOff() {
        let result = WidgetEvaluator.evaluate(wifiOff, context: context(SourceReadings(wifiIsOn: nil)))
        #expect(!result.presentation.isVisible)
    }

    @Test("Turning Wi-Fi back on removes the item again")
    func wifiComesBack() {
        let off = WidgetEvaluator.evaluate(wifiOff, context: context(SourceReadings(wifiIsOn: false)))
        let on = WidgetEvaluator.evaluate(wifiOff, context: context(SourceReadings(wifiIsOn: true)), state: off.state)
        #expect(off.presentation.isVisible)
        #expect(!on.presentation.isVisible)
    }

    // MARK: Logic

    @Test("On/off tests its input", arguments: [
        (OnOffSettings.Test.isTrue, FlowValue.flag(true), true),
        (.isTrue, .flag(false), false),
        (.isTrue, .none, false),
        (.isFalse, .flag(false), true),
        (.isFalse, .none, false),
        (.above, .number(0.8, .fraction), true),
        (.above, .number(0.2, .fraction), false),
        (.above, .none, false),
        (.below, .number(0.2, .fraction), true),
        (.below, .text("0.9"), false),
        (.equalsText, .text("AirPods"), true),
        (.equalsText, .text("Speakers"), false),
    ])
    func onOffTests(test: OnOffSettings.Test, input: FlowValue, expected: Bool) {
        #expect(WidgetEvaluator.test(OnOffSettings(test: test, threshold: 0.5, text: "airpods"), input) == expected)
    }

    @Test("A switch picks the wired value, or its own text when nothing is wired")
    func switchPicks() {
        let widget = WidgetDefinition(title: "S", nodes: [
            WidgetNode(id: "bat", name: "Charging", kind: .battery(BatterySettings(field: .isCharging))),
            WidgetNode(id: "sw", name: "Switch", kind: .switch(SwitchSettings(whenOn: "Plugged in", whenOff: "On battery")), inputs: ["bat"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["sw"]),
        ])
        #expect(WidgetEvaluator.evaluate(widget, context: context(SourceReadings(isCharging: true))).presentation.parts == [.text("Plugged in")])
        #expect(WidgetEvaluator.evaluate(widget, context: context(SourceReadings(isCharging: false))).presentation.parts == [.text("On battery")])
    }

    @Test("A switch prefers a wired input to its own text")
    func switchWired() {
        let widget = WidgetDefinition(title: "S", nodes: [
            WidgetNode(id: "bat", name: "Level", kind: .battery(BatterySettings(field: .level))),
            WidgetNode(id: "ch", name: "Charging", kind: .battery(BatterySettings(field: .isCharging))),
            WidgetNode(id: "sw", name: "Switch", kind: .switch(SwitchSettings(whenOn: "x", whenOff: "y")), inputs: ["ch", "bat", ""]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["sw"]),
        ])
        let on = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(batteryLevel: 0.5, isCharging: true)))
        #expect(on.presentation.parts == [.text("50%")])
        let off = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(batteryLevel: 0.5, isCharging: false)))
        #expect(off.presentation.parts == [.text("y")])
    }

    @Test("A variable holds what was wired in last, and a template reads it by name")
    func variableHolds() {
        let widget = WidgetDefinition(title: "V", nodes: [
            WidgetNode(id: "cpu", name: "CPU", kind: .cpu),
            WidgetNode(id: "var", name: "Var", kind: .variable(VariableSettings(variableName: "load", initialValue: "idle")), inputs: ["cpu"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "CPU {load} / {value}")), inputs: ["cpu"]),
        ])
        let first = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(cpu: 0.5)))
        #expect(first.presentation.parts == [.text("CPU 50% / 50%")])
        // The reading goes missing: the variable keeps the last value it was given.
        let second = WidgetEvaluator.evaluate(widget, context: context(), state: first.state)
        #expect(second.presentation.parts == [.text("CPU 50% / –")])
    }

    @Test("A variable with nothing wired to it shows what it starts as")
    func variableInitial() {
        let widget = WidgetDefinition(title: "V", nodes: [
            WidgetNode(id: "var", name: "Var", kind: .variable(VariableSettings(variableName: "mood", initialValue: "calm"))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{mood} {unknown}"))),
        ])
        #expect(WidgetEvaluator.evaluate(widget, context: context()).presentation.parts == [.text("calm {unknown}")])
    }

    @Test("A delay passes a change only once it has held for the delay")
    func delayHolds() {
        let widget = WidgetDefinition(title: "D", nodes: [
            WidgetNode(id: "wifi", name: "Wi-Fi", kind: .wifi(WiFiSettings(field: .isOn))),
            WidgetNode(id: "delay", name: "Delay", kind: .delay(DelaySettings(seconds: 10)), inputs: ["wifi"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{value}")), inputs: ["delay"]),
        ])
        var state = FlowState()
        func show(_ on: Bool, at offset: TimeInterval) -> String? {
            let result = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(wifiIsOn: on), at: offset), state: state)
            state = result.state
            if case let .text(text)? = result.presentation.parts.first { return text }
            return nil
        }
        #expect(show(true, at: 0) == "On")
        #expect(show(false, at: 1) == "On")
        #expect(show(false, at: 10) == "On")
        #expect(show(false, at: 11) == "Off")
        // A blip that returns before the delay never gets through.
        #expect(show(true, at: 12) == "Off")
        #expect(show(false, at: 20) == "Off")
        #expect(show(false, at: 40) == "Off")
    }

    @Test("Only for a duration is on for that long after the input turns on, then off until it turns on again")
    func durationLimits() {
        let widget = WidgetDefinition(title: "F", nodes: [
            WidgetNode(id: "ch", name: "Charging", kind: .battery(BatterySettings(field: .isCharging))),
            WidgetNode(id: "for", name: "For", kind: .forDuration(DurationSettings(seconds: 5)), inputs: ["ch"]),
            WidgetNode(id: "t", name: "Plugged in", kind: .text(TextSettings(template: "Plugged in")), gate: "for"),
        ])
        var state = FlowState()
        func visible(_ charging: Bool, at offset: TimeInterval) -> Bool {
            let result = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(isCharging: charging), at: offset), state: state)
            state = result.state
            return result.presentation.isVisible
        }
        #expect(!visible(false, at: 0))
        #expect(visible(true, at: 1))
        #expect(visible(true, at: 5.9))
        #expect(!visible(true, at: 6))
        #expect(!visible(true, at: 60))
        #expect(!visible(false, at: 61))
        #expect(visible(true, at: 62))
    }

    @Test("A timer counts intervals from when the widget started, or alternates")
    func timerCounts() {
        func text(_ mode: TimerSettings.Mode, at offset: TimeInterval) -> String? {
            let widget = WidgetDefinition(title: "T", nodes: [
                WidgetNode(id: "tm", name: "Timer", kind: .timer(TimerSettings(intervalSeconds: 2, mode: mode))),
                WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["tm"]),
            ])
            if case let .text(value)? = WidgetEvaluator.evaluate(widget, context: context(at: offset)).presentation.parts.first { return value }
            return nil
        }
        #expect(text(.ticks, at: 0) == "0")
        #expect(text(.ticks, at: 5) == "2")
        #expect(text(.alternating, at: 1) == "Off")
        #expect(text(.alternating, at: 3) == "On")
        #expect(text(.alternating, at: 5) == "Off")
    }

    @Test("A network step reads the download, the upload or both, and shows nothing for a rate it doesn't have")
    func networkDirections() {
        func text(_ direction: NetworkSettings.Direction, _ readings: SourceReadings) -> String? {
            let widget = WidgetDefinition(title: "N", nodes: [
                WidgetNode(id: "net", name: "Network", kind: .network(NetworkSettings(direction: direction))),
                WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{value}")), inputs: ["net"]),
            ])
            if case let .text(value)? = WidgetEvaluator.evaluate(widget, context: context(readings)).presentation.parts.first { return value }
            return nil
        }
        let both = SourceReadings(networkDownload: 7200, networkUpload: 1500)
        #expect(text(.download, both) == "7.2 KB/s")
        #expect(text(.upload, both) == "1.5 KB/s")
        #expect(text(.total, both) == "8.7 KB/s", "download and upload added together")
        #expect(text(.total, SourceReadings(networkDownload: 600, networkUpload: 300)) == "900 B/s")
        // A missing half is no reading, not zero: "both" with one half missing says so instead of showing half of it.
        let downloadOnly = SourceReadings(networkDownload: 7200, networkUpload: nil)
        #expect(text(.download, downloadOnly) == "7.2 KB/s")
        #expect(text(.upload, downloadOnly) == "–")
        #expect(text(.total, downloadOnly) == "–")
        #expect(text(.total, SourceReadings()) == "–")
    }

    @Test("External sources give the value the engine fetched for the node")
    func externalValues() {
        let widget = WidgetDefinition(title: "E", nodes: [
            WidgetNode(id: "r", name: "Random", kind: .random(RandomSettings())),
            WidgetNode(id: "f", name: "File", kind: .fileContents(FileContentsSettings(path: "/tmp/x"))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{value}")), inputs: ["r"]),
            WidgetNode(id: "t2", name: "T2", kind: .text(TextSettings(template: "file: {value}")), inputs: ["f"]),
        ])
        let given = context(external: ["r": .number(42), "f": .text("hello")])
        #expect(WidgetEvaluator.evaluate(widget, context: given).presentation.parts == [.text("42"), .text("file: hello")])
        #expect(WidgetEvaluator.evaluate(widget, context: context()).presentation.parts == [.text("–"), .text("file: –")])
    }

    // MARK: Outputs

    @Test("An icon shows a symbol or an emoji, and an item's image or a placeholder")
    func icons() {
        let widget = WidgetDefinition(title: "I", nodes: [
            WidgetNode(id: "img", name: "Image", kind: .itemImage(ItemImageSettings(bundleIdentifier: "com.example"))),
            WidgetNode(id: "a", name: "A", kind: .icon(IconSettings(content: .symbol, symbolName: "bolt.fill"))),
            WidgetNode(id: "b", name: "B", kind: .icon(IconSettings(content: .emoji, emoji: "🌧"))),
            WidgetNode(id: "c", name: "C", kind: .icon(IconSettings(content: .image)), inputs: ["img"]),
        ])
        let png = Data([1, 2, 3])
        #expect(WidgetEvaluator.evaluate(widget, context: context(external: ["img": .image(png)])).presentation.parts == [.symbol("bolt.fill"), .emoji("🌧"), .image(png)])
        // No picture arrived: the item says so with a placeholder.
        #expect(WidgetEvaluator.evaluate(widget, context: context()).presentation.parts.last == .symbol("questionmark.square.dashed"))
    }

    @Test("A menu alone doesn't put an item in the bar")
    func menuAloneIsNotVisible() {
        let widget = WidgetDefinition(title: "M", nodes: [
            WidgetNode(id: "m", name: "Menu", kind: .menu(MenuSettings(entries: [MenuEntry(id: "e", title: "Hello")]))),
        ])
        let result = WidgetEvaluator.evaluate(widget, context: context())
        #expect(result.presentation.menu.map(\.title) == ["Hello"])
        #expect(!result.presentation.isVisible)
    }

    @Test("A drop-down is built from data: each entry reads its own input")
    func menuFromData() {
        let widget = WidgetDefinition(title: "M", nodes: [
            WidgetNode(id: "cpu", name: "CPU", kind: .cpu),
            WidgetNode(id: "mem", name: "Memory", kind: .memory),
            WidgetNode(id: "i", name: "Icon", kind: .icon(IconSettings())),
            WidgetNode(id: "m", name: "Menu", kind: .menu(MenuSettings(entries: [
                MenuEntry(id: "1", title: "CPU {value}", input: "cpu"),
                MenuEntry(id: "2", title: "Memory {value}", input: "mem"),
                MenuEntry(id: "3", title: ""),
            ]))),
        ])
        let result = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(cpu: 0.25, memory: 0.5)))
        #expect(result.presentation.menu.map(\.title) == ["CPU 25%", "Memory 50%"])
    }

    @Test("A gate that points at nothing hides the output")
    func danglingGate() {
        let widget = WidgetDefinition(title: "G", nodes: [WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "x")), gate: "gone")])
        #expect(!WidgetEvaluator.evaluate(widget, context: context()).presentation.isVisible)
    }

    @Test("Steps that read each other in a loop give nothing instead of hanging")
    func cycleTerminates() {
        let widget = WidgetDefinition(title: "C", nodes: [
            WidgetNode(id: "a", name: "A", kind: .delay(DelaySettings(seconds: 1)), inputs: ["b"]),
            WidgetNode(id: "b", name: "B", kind: .delay(DelaySettings(seconds: 1)), inputs: ["a"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["a"]),
        ])
        #expect(WidgetEvaluator.evaluate(widget, context: context()).presentation.parts == [.text("–")])
    }

    @Test("A node removed from the widget forgets what it remembered")
    func stateIsPruned() {
        var widget = memoryGraph
        let first = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(memory: 0.5)))
        #expect(first.state["graph"]?.history == [0.5])
        widget.nodes.removeAll { $0.id == "graph" }
        #expect(WidgetEvaluator.evaluate(widget, context: context(SourceReadings(memory: 0.5)), state: first.state).state.isEmpty)
    }

    @Test("A step turned into another kind starts with a clean memory")
    func stateResetsOnKindChange() {
        var widget = WidgetDefinition(title: "K", nodes: [
            WidgetNode(id: "w", name: "W", kind: .wifi(WiFiSettings())),
            WidgetNode(id: "x", name: "X", kind: .forDuration(DurationSettings(seconds: 5)), inputs: ["w"]),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{value}")), inputs: ["x"]),
        ])
        let first = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(wifiIsOn: true)))
        #expect(first.state["x"]?.since == t0)
        // The same step becomes a delay: it must not inherit the duration's start time.
        widget.nodes[1].kind = .delay(DelaySettings(seconds: 5))
        let second = WidgetEvaluator.evaluate(widget, context: context(SourceReadings(wifiIsOn: true), at: 100), state: first.state)
        #expect(second.state["x"]?.kind == "delay")
        #expect(second.state["x"]?.since == t0.addingTimeInterval(100))
    }

    @Test("Source nodes needed are listed so only those are read")
    func sourceNeeds() {
        #expect(memoryGraph.sourceNeeds == .memory)
        #expect(wifiOff.sourceNeeds == .wifi)
        #expect(WidgetDefinition(title: "x").sourceNeeds.isEmpty)
    }

    // MARK: Values

    @Test("Values read as numbers, flags and text")
    func values() {
        #expect(FlowValue.text(" 12 ").asNumber == 12)
        #expect(FlowValue.text("abc").asNumber == nil)
        #expect(FlowValue.flag(true).asNumber == 1)
        #expect(FlowValue.number(.infinity).asNumber == nil)
        #expect(!FlowValue.text("Off").isTruthy)
        #expect(FlowValue.text("anything").isTruthy)
        #expect(!FlowValue.number(0).isTruthy)
        #expect(FlowValue.number(0.256, .fraction).displayText == "26%")
        #expect(FlowValue.number(1_500_000, .bytesPerSecond).displayText == "1.5 MB/s")
        #expect(FlowValue.number(512, .bytesPerSecond).displayText == "512 B/s")
        #expect(FlowValue.number(3, .seconds).displayText == "3 s")
        #expect(FlowValue.number(2.5).displayText == "2.5")
    }

    @Test("A template with an unclosed brace keeps the rest as written")
    func templateEdges() {
        #expect(WidgetEvaluator.expand("a {value", value: .number(1), variables: [:]) == "a {value")
        #expect(WidgetEvaluator.expand("{value}{value}", value: .number(1), variables: [:]) == "11")
    }
}
