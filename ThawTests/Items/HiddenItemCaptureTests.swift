//
//  HiddenItemCaptureTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Hidden item capture", .serialized, .scratchDefaults)
struct HiddenItemCaptureTests {
    @Test("The tally counts pictures and lists each missing name once")
    func tally() {
        let result = HiddenItemCaptureResult.tally([
            (id: "h", name: "Hue Sync", hasImage: true),
            (id: "o1", name: "OneDrive", hasImage: false),
            (id: "o2", name: "OneDrive", hasImage: false),
            (id: "t", name: "Tailscale", hasImage: false),
        ])
        #expect(result.captured == 1)
        #expect(result.total == 4)
        #expect(result.missing == [.init(name: "OneDrive", ids: ["o1", "o2"]), .init(name: "Tailscale", ids: ["t"])], "every id behind a name")
    }

    @Test("A full menu bar gets its own message instead of a list of missing pictures")
    func fullBarMessage() {
        let message = HiddenItemCaptureButton.message(for: .fullBar)
        #expect(message.contains("full"))
        #expect(!message.contains("Captured"))
        #expect(HiddenItemCaptureResult.tally([(id: "t", name: "Tailscale", hasImage: false)]).barIsFull == false)
    }

    @Test("Items left alone for already having a good picture are counted apart, not as missing")
    func keptPicturesAreCountedApart() {
        let result = HiddenItemCaptureResult.tally([(id: "t", name: "Tailscale", hasImage: true)], kept: 3)
        #expect(result.captured == 1)
        #expect(result.total == 1)
        #expect(result.kept == 3)
        #expect(result.missing.isEmpty)
        #expect(HiddenItemCaptureButton.message(for: result).contains("3"))
        #expect(HiddenItemCaptureButton.message(for: .tally([(id: "t", name: "Tailscale", hasImage: true)])).contains("kept") == false)
    }

    @Test("Option-click retakes every picture; a plain click only the missing and weak ones")
    func optionRetakesAll() {
        #expect(HiddenItemCaptureButton.retakesAll(modifierFlags: [.option]))
        #expect(HiddenItemCaptureButton.retakesAll(modifierFlags: [.option, .shift]))
        #expect(!HiddenItemCaptureButton.retakesAll(modifierFlags: []))
        #expect(!HiddenItemCaptureButton.retakesAll(modifierFlags: [.command]))
    }

    @Test("Holding Option shows what the click will do, and a result with kept pictures says how to retake them")
    func optionIsDiscoverable() {
        #expect(HiddenItemCaptureButton.title(retakingAll: false) == "Capture Hidden Items")
        #expect(HiddenItemCaptureButton.title(retakingAll: true) == "Retake All Pictures")
        let kept = HiddenItemCaptureButton.message(for: .tally([(id: "t", name: "Tailscale", hasImage: true)], kept: 2))
        #expect(kept.hasSuffix("Option-click to retake them too."))
        let none = HiddenItemCaptureButton.message(for: .tally([(id: "t", name: "Tailscale", hasImage: true)]))
        #expect(!none.contains("Option-click"))
    }

    /// Preserves kept-picture accounting for both unchanged and rebuilt window identities.
    @Test("A kept picture stays kept when the menu bar rebuilds its window", arguments: [UInt32(9), UInt32(10)])
    func rebuiltKeptPicture(windowID: UInt32) {
        let current = item(.string("com.example.app"), "Item-0")
        let saved = MenuBarItemTag(namespace: current.tag.namespace, title: current.tag.title, windowID: windowID, instanceIndex: 0)
        let result = MenuBarItemImageCache.hiddenItemCaptureResult(items: [current], alreadyGood: [saved], newlyCaptured: [])
        #expect(result.tallied == HiddenItemCaptureResult(captured: 0, total: 0, missing: [], kept: 1))
    }

    /// Counts a fresh capture independently of whether the item already had a good picture.
    @Test("A new picture counts even when replacing a kept picture", arguments: [false, true])
    func newlyCapturedPicture(wasGood: Bool) {
        let current = item(.string("com.example.app"), "Item-0")
        let saved = MenuBarItemTag(namespace: current.tag.namespace, title: current.tag.title, windowID: 10, instanceIndex: 0)
        let result = MenuBarItemImageCache.hiddenItemCaptureResult(
            items: [current], alreadyGood: wasGood ? [saved] : [], newlyCaptured: [saved]
        )
        #expect(result.tallied == HiddenItemCaptureResult(captured: 1, total: 1, missing: [], kept: 0))
    }

    /// Prevents another instance's kept picture from concealing this item's failed capture.
    @Test("A kept picture of another instance does not hide a missing picture")
    func differentInstanceIsMissing() {
        let current = item(.string("com.example.app"), "Item-0")
        let other = MenuBarItemTag(namespace: current.tag.namespace, title: current.tag.title, windowID: 10, instanceIndex: 1)
        let result = MenuBarItemImageCache.hiddenItemCaptureResult(items: [current], alreadyGood: [other], newlyCaptured: [])
        #expect(result.tallied == HiddenItemCaptureResult(captured: 0, total: 1, missing: [.init(name: current.displayName)]))
    }

    private func item(_ namespace: MenuBarItemTag.Namespace, _ title: String, width: CGFloat = 24) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: title, windowID: 9, instanceIndex: 0),
            windowID: 9,
            ownerPID: 1,
            sourcePID: 1,
            bounds: CGRect(x: 900, y: 4, width: width, height: 24),
            title: nil,
            isOnScreen: true
        )
    }

    /// Counts both new and kept pictures after Native hiding narrows an item's parked frame.
    @Test("A narrow parked item with a confirmed picture stays in the result", arguments: [false, true])
    func narrowPicturedItemsAreCounted(newlyCaptured: Bool) {
        let current = item(.string("com.example.app"), "Item-0", width: 2)
        let pictured = MenuBarItemTag(namespace: current.tag.namespace, title: current.tag.title, windowID: 10, instanceIndex: 0)
        let result = MenuBarItemImageCache.hiddenItemCaptureResult(
            items: [current], alreadyGood: newlyCaptured ? [] : [pictured], newlyCaptured: newlyCaptured ? [pictured] : []
        )
        let expected = newlyCaptured
            ? HiddenItemCaptureResult(captured: 1, total: 1, missing: [])
            : HiddenItemCaptureResult(captured: 0, total: 0, missing: [], kept: 1)
        #expect(result.tallied == expected)
    }

    /// Leaves truly blank items out rather than reporting them as failed captures.
    @Test("A narrow item without a picture stays excluded")
    func narrowUnpicturedItemsAreExcluded() {
        let current = item(.string("com.example.app"), "Item-0", width: 2)
        let result = MenuBarItemImageCache.hiddenItemCaptureResult(items: [current], alreadyGood: [], newlyCaptured: [])
        #expect(result == HiddenItemCaptureResult(captured: 0, total: 0, missing: []))
    }

    /// Keeps switched-off system modules excluded even if the tally contains their tags.
    @Test("Control Center modules stay excluded even with a recorded picture")
    func picturedControlCenterModulesAreExcluded() {
        let current = item(.menuBarAgent, "com.apple.menuextra.bluetooth")
        let result = MenuBarItemImageCache.hiddenItemCaptureResult(items: [current], alreadyGood: [], newlyCaptured: [current.tag])
        #expect(result == HiddenItemCaptureResult(captured: 0, total: 0, missing: []))
    }

    @Test("A hidden Control Center module is left out, since showing it never draws it")
    func controlCenterModulesAreSkipped() {
        #expect(RevealCapturePrewarm.skips(item(.menuBarAgent, "com.apple.menuextra.bluetooth")))
        #expect(RevealCapturePrewarm.skips(item(.menuBarAgent, "com.apple.menuextra.wifi")))
        #expect(!RevealCapturePrewarm.skips(item(.string("com.example.app"), "Item-0")))
        #expect(!RevealCapturePrewarm.skips(item(.string("com.example.app"), "Item-0", width: 2)), "A blank item is revealed too")
    }

    @Test("Each outcome gets a message, naming what's missing")
    func messages() {
        let complete = HiddenItemCaptureResult(captured: 2, total: 2, missing: [])
        #expect(!HiddenItemCaptureButton.message(for: complete).contains("No new picture"))
        let partial = HiddenItemCaptureResult(captured: 1, total: 2, missing: [.init(name: "Tailscale", ids: ["t"])])
        #expect(HiddenItemCaptureButton.message(for: partial, isScreened: { _ in false }).contains("Tailscale"))
    }
}

extension HiddenItemCaptureResult {
    /// The counts and names alone, without the ids behind each name or what was counted (#499), as these tests compare.
    var tallied: HiddenItemCaptureResult {
        var result = HiddenItemCaptureResult(captured: captured, total: total, missing: missing.map { .init(name: $0.name) }, kept: kept, barIsFull: barIsFull)
        result.hasLockedSections = hasLockedSections
        result.hasLeftOutItems = hasLeftOutItems
        return result
    }
}
