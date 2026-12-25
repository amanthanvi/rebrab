//
//  HiddenItemCaptureHostUnlockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, #499: Capture Hidden Items in a Layout or preview host names only what that host lists now, and gives no
/// count while an item it counted is screened there. Items its own Unlock couldn't lease get one line that names none.
@MainActor
@Suite("Capture Hidden Items in a host that unlocked a section for itself", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct HiddenItemCaptureHostUnlockTests {
    private let unlock = String(localized: "Unlock your locked sections first to capture their items.")
    private let leftOut = String(localized: "Some items couldn't be captured yet.")

    @Test("A name shows only while none of the items behind it is screened")
    func nameGoesWithAnyScreenedItem() {
        let result = HiddenItemCaptureResult(captured: 0, total: 2, missing: [.init(name: "Tailscale", ids: ["h", "a"])])
        #expect(HiddenItemCaptureButton.message(for: result, isScreened: { _ in false }).contains("Tailscale"))
        #expect(!HiddenItemCaptureButton.message(for: result, isScreened: { $0 == "a" }).contains("Tailscale"), "M46")
        #expect(!HiddenItemCaptureButton.message(for: result).contains("Tailscale"), "the default screens everything")
        let nameless = HiddenItemCaptureResult(captured: 0, total: 1, missing: [.init(name: "Nameless")])
        #expect(!HiddenItemCaptureButton.message(for: nameless, isScreened: { _ in false }).contains("Nameless"), "a name with no items")
    }

    @Test("While an item it counted is screened, the message gives no count and no name, only what to do")
    func countsGoWithAScreenedContributor() {
        var result = HiddenItemCaptureResult(captured: 1, total: 2, missing: [.init(name: "Tailscale", ids: ["t"])], kept: 1)
        result.counted = ["t", "c", "k"]
        #expect(HiddenItemCaptureButton.message(for: result, isScreened: { $0 == "k" }) == unlock, "a kept item screened (M47)")
        #expect(HiddenItemCaptureButton.message(for: result) == unlock, "never an empty message, even with nothing locked")
        result.hasLeftOutItems = true
        #expect(HiddenItemCaptureButton.message(for: result, isScreened: { $0 == "k" }) == unlock + " " + leftOut)
        #expect(HiddenItemCaptureButton.message(for: result, isScreened: { _ in false }).hasPrefix("Captured 1 of 2 items."))
    }

    @Test("Items left out get one line naming none, never a count of nothing")
    func leftOutItemsGetOneLine() {
        var result = HiddenItemCaptureResult(captured: 0, total: 0, missing: [])
        result.hasLeftOutItems = true
        #expect(HiddenItemCaptureButton.message(for: result, isScreened: { _ in false }) == leftOut, "M49a, M49b")
        #expect(HiddenItemCaptureButton.message(for: result, lockedNow: true) == unlock + " " + leftOut)
        result = HiddenItemCaptureResult(captured: 1, total: 1, missing: [])
        result.hasLeftOutItems = true
        #expect(HiddenItemCaptureButton.message(for: result).hasSuffix(" " + leftOut))
    }

    @Test("A result built without what it counted keeps its counts; permission and a full bar say their own")
    func otherMessagesStand() {
        let message = HiddenItemCaptureButton.message(for: HiddenItemCaptureResult(captured: 1, total: 2, missing: [.init(name: "Sol")]))
        #expect(message == "Captured 1 of 2 items.", "\(message)")
        #expect(HiddenItemCaptureButton.message(for: nil).contains("Screen Recording"), "a nil for a current opening")
        #expect(HiddenItemCaptureButton.message(for: .fullBar).contains("full"))
    }
}
