//
//  WidgetTextCapTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import WidgetsCore

/// A text value can be as long as a page's first line, so the item's title is cut to fit beside other items.
@Suite("A step's text is capped before it becomes the item's title")
struct WidgetTextCapTests {
    private let limit = WidgetText.titleLimit

    @Test("200 characters, what a source keeps of its first line, become the cap and an ellipsis", arguments: [200, 576])
    func longLineIsCut(length: Int) {
        let line = String(repeating: "a", count: length)
        let capped = WidgetText.capped(line, to: limit)
        #expect(capped == String(repeating: "a", count: limit) + "…")
        #expect(capped.count == limit + 1)
    }

    @Test("Text at the cap, and one character under it, is left as it is")
    func shortTextIsKept() {
        let atCap = String(repeating: "b", count: limit)
        let underCap = String(repeating: "c", count: limit - 1)
        #expect(WidgetText.capped(atCap, to: limit) == atCap)
        #expect(WidgetText.capped(underCap, to: limit) == underCap)
        #expect(WidgetText.capped("", to: limit) == "")
    }

    @Test("Emoji and letters with combining marks are cut between characters, never inside one")
    func graphemesStayWhole() {
        let family = "👨‍👩‍👧‍👦"
        let families = String(repeating: family, count: limit + 5)
        let cutFamilies = WidgetText.capped(families, to: limit)
        #expect(cutFamilies == String(repeating: family, count: limit) + "…")
        // "é" as e plus a combining acute accent: each is one character of two scalars.
        let accented = String(repeating: "e\u{301}", count: limit + 3)
        let cutAccented = WidgetText.capped(accented, to: limit)
        #expect(cutAccented == String(repeating: "e\u{301}", count: limit) + "…")
        #expect(cutAccented.unicodeScalars.dropLast().last == "\u{301}", "The last kept character keeps its accent")
    }

    @Test("A script's and a web page's values reach the title capped, and the spoken text at the longer bound")
    func scriptAndWebValuesAreCapped() {
        let long = String(repeating: "x", count: 577)
        let widget = WidgetDefinition(title: "Sources", nodes: [
            WidgetNode(id: "s", name: "Script", kind: .script(ScriptSettings(path: "/bin/date"))),
            WidgetNode(id: "w", name: "Page", kind: .urlRequest(URLRequestSettings(url: "https://example.com"))),
            WidgetNode(id: "ts", name: "Script text", kind: .text(TextSettings(template: "{value}")), inputs: ["s"]),
            WidgetNode(id: "tw", name: "Page text", kind: .text(TextSettings(template: "{value}")), inputs: ["w"]),
            WidgetNode(id: "m", name: "Menu", kind: .menu(MenuSettings(entries: [MenuEntry(title: "{value}")])), inputs: ["w"]),
        ])
        let context = FlowContext(
            now: Date(), startedAt: Date(), readings: SourceReadings(),
            external: ["s": .text(long), "w": .text(long)]
        )
        let presentation = WidgetEvaluator.evaluate(widget, context: context).presentation
        let title = String(repeating: "x", count: WidgetText.titleLimit) + "…"
        #expect(presentation.parts == [.text(title), .text(title)])
        let spoken = String(repeating: "x", count: WidgetText.longLimit) + "…"
        #expect(presentation.spokenParts == [spoken, spoken])
        #expect(presentation.menu.map(\.title) == [spoken])
    }

    @Test("A short reading is shown whole, in the title and in the spoken text")
    func shortReadingIsWhole() {
        let widget = WidgetDefinition(title: "CPU", nodes: [
            WidgetNode(id: "s", name: "Script", kind: .script(ScriptSettings(path: "/bin/date"))),
            WidgetNode(id: "t", name: "Text", kind: .text(TextSettings(template: "CPU {value}")), inputs: ["s"]),
        ])
        let context = FlowContext(now: Date(), startedAt: Date(), readings: SourceReadings(), external: ["s": .text("49%")])
        let presentation = WidgetEvaluator.evaluate(widget, context: context).presentation
        #expect(presentation.parts == [.text("CPU 49%")])
        #expect(presentation.spokenText == "CPU 49%")
    }

    @MainActor
    @Test("Drawn, a capped title stays within its width, even in wide characters")
    func drawnWidthIsBounded() {
        let padding: CGFloat = 8
        let wide = WidgetText.capped(String(repeating: "W", count: 200), to: WidgetText.titleLimit)
        let cjk = WidgetText.capped(String(repeating: "漢", count: 200), to: WidgetText.titleLimit)
        for text in [wide, cjk] {
            let image = WidgetItemPublisher.image(for: [.text(text)], darkMenuBar: false)
            #expect(image.size.width <= WidgetText.titleMaxWidth + padding)
            #expect(image.size.width > 100)
        }
    }
}
