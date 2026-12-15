//
//  ItemHintViewTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// The hint badges driven with the keys, hosted off screen.
///
/// Set TEST_RUNNER_SEARCH_SCREENSHOT_DIR when running xcodebuild test to also save a PNG of the focus.
@MainActor
@Suite("Item hint view", .serialized, .scratchDefaults)
struct ItemHintViewTests {
    private typealias World = LayoutEditorWorld
    private typealias Hint = ItemHints.Hint

    private struct Outcome {
        var chosen = [Character]()
        var cancelled = 0
    }

    private final class Box {
        var outcome = Outcome()
    }

    private func makeView(_ titles: [String]) -> (view: ItemHints.HintView, box: Box, hints: [Hint]) {
        let letters = Array("asdfghjkl")
        let hints = titles.enumerated().map { index, title -> Hint in
            let item = World.item(title)
            Defaults.set([item.uniqueIdentifier: title], forKey: .menuBarItemCustomNames)
            return Hint(letter: letters[index], item: item, bounds: CGRect(x: 40 + CGFloat(index) * 70, y: 0, width: 34, height: 24))
        }
        let box = Box()
        let view = ItemHints.HintView(
            hints: hints,
            screenFrame: CGRect(x: 0, y: 0, width: 640, height: 400)
        ) { box.outcome.chosen.append($0.letter) } onCancel: {
            box.outcome.cancelled += 1
        }
        view.frame = CGRect(x: 0, y: 0, width: 640, height: 26)
        return (view, box, hints)
    }

    private func press(_ keyCode: UInt16, characters: String = "", on view: NSView, modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
        view.keyDown(with: event)
    }

    @Test("Right moves the focus along the bar and Return opens the focused item")
    func walkAndOpen() throws {
        let (view, box, hints) = makeView(["Wi-Fi", "Battery", "Clock"])
        #expect(view.focusedIndex == nil)

        try press(124, on: view)
        try press(124, on: view)
        #expect(view.focusedIndex == 1)
        try press(123, on: view)
        #expect(view.focusedIndex == 0)

        try press(36, on: view)
        #expect(box.outcome.chosen == [hints[0].letter])
        #expect(box.outcome.cancelled == 0)
    }

    @Test("Left from nothing lands on the last item, and End and Home reach the ends")
    func ends() throws {
        let (view, _, _) = makeView(["Wi-Fi", "Battery", "Clock"])
        try press(123, on: view)
        #expect(view.focusedIndex == 2)
        try press(115, on: view)
        #expect(view.focusedIndex == 0)
        try press(119, on: view)
        #expect(view.focusedIndex == 2)
    }

    @Test("Return with nothing focused only closes, and a letter still opens its item")
    func returnAndLetters() throws {
        let (view, box, hints) = makeView(["Wi-Fi", "Battery"])
        try press(36, on: view)
        #expect(box.outcome.cancelled == 1)
        #expect(box.outcome.chosen.isEmpty)

        try press(0, characters: String(hints[1].letter), on: view)
        #expect(box.outcome.chosen == [hints[1].letter])
    }

    @Test("Escape and an arrow with a modifier held close the badges as any other key does")
    func otherKeysClose() throws {
        let (view, box, _) = makeView(["Wi-Fi", "Battery"])
        try press(53, on: view)
        try press(124, on: view, modifiers: .command)
        #expect(box.outcome.cancelled == 2)
        #expect(view.focusedIndex == nil)
    }

    @Test("The overlay is one accessible group that says how to use it")
    func accessibility() {
        let (view, _, _) = makeView(["Wi-Fi"])
        #expect(view.isAccessibilityElement())
        #expect(view.accessibilityRole() == .group)
        #expect(view.accessibilityLabel() == "Menu bar item hints")
        #expect(view.accessibilityHelp()?.contains("Arrow") == true)
    }

    @Test("The focused badge is drawn apart from the others")
    func focusLook() throws {
        let (view, _, _) = makeView(["Wi-Fi", "Battery", "Clock", "Focus", "Sound"])
        let before = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: before)

        try press(124, on: view)
        try press(124, on: view)
        try press(124, on: view)
        let after = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: after)

        #expect(before.representation(using: .png, properties: [:]) != after.representation(using: .png, properties: [:]))
        if let folder = ProcessInfo.processInfo.environment["SEARCH_SCREENSHOT_DIR"] {
            let directory = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // The strip is small; enlarge it so the badges can be read.
            let scaled = NSImage(size: CGSize(width: 1280, height: 52))
            scaled.lockFocus()
            NSColor(white: 0.18, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 1280, height: 52).fill()
            NSImage(size: view.bounds.size, flipped: false) { _ in
                view.cacheDisplay(in: view.bounds, to: after)
                after.draw(in: view.bounds)
                return true
            }.draw(in: CGRect(x: 0, y: 0, width: 1280, height: 52))
            scaled.unlockFocus()
            let tiff = try #require(scaled.tiffRepresentation)
            let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: directory.appending(path: "qs017-hint-keyboard-focus.png"))
        }
    }
}
