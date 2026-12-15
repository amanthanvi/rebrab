//
//  TrayMachineTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

@Suite("Tray machine")
struct TrayMachineTests {
    private static let now = ContinuousClock.now

    private func machine(
        opensOnHover: Bool = true,
        hoverDelay: TimeInterval = 0,
        opensOnClick: Bool = true,
        autoHideDelay: TimeInterval = 0.4
    ) -> TrayMachine {
        TrayMachine(settings: .init(
            opensOnHover: opensOnHover,
            hoverDelay: hoverDelay,
            opensOnClick: opensOnClick,
            autoHideDelay: autoHideDelay
        ))
    }

    private func previewing(opensOnHover: Bool = true, hoverDelay: TimeInterval = 0.3) -> TrayMachine {
        var tray = TrayMachine(settings: .init(opensOnHover: opensOnHover, hoverDelay: hoverDelay, previewsOnHover: true))
        tray.canPreview = true
        return tray
    }

    /// A machine driven into each phase, with the time it got there.
    private func machine(in phase: String) -> TrayMachine {
        var tray = machine(hoverDelay: 0.5)
        switch phase {
        case "opening":
            tray.handle(.pointerEntered, now: Self.now)
        // Opened by a click with the pointer then counted inside, so no hold is left over.
        case "open":
            tray.handle(.clicked, now: Self.now)
            tray.handle(.pointerEntered, now: Self.now)
        case "closing":
            tray.handle(.clicked, now: Self.now)
            tray.handle(.pointerEntered, now: Self.now)
            tray.handle(.pointerExited, now: Self.now)
        default:
            break
        }
        return tray
    }

    @Test("Starts closed with no deadline")
    func startsClosed() {
        let tray = machine()
        #expect(tray.phase == .closed)
        #expect(!tray.isOpen)
        #expect(tray.deadline == nil)
    }

    @Test("Settings clamp negative delays to zero")
    func settingsClamp() {
        let settings = TrayMachine.Settings(hoverDelay: -1, autoHideDelay: -2)
        #expect(settings.hoverDelay == 0)
        #expect(settings.autoHideDelay == 0)
    }

    @Test("By default the pointer rests 0.3 s before the tray opens")
    func defaultSettings() {
        #expect(TrayMachine.Settings() == .init(opensOnHover: true, hoverDelay: 0.3, opensOnClick: true, autoHideDelay: 0.4))

        var tray = TrayMachine()
        tray.handle(.pointerEntered, now: Self.now)
        #expect(tray.phase == .opening(at: Self.now.advanced(by: .seconds(0.3))))
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.3)))
        #expect(tray.phase == .open)
    }

    @Test("A pointer passing over the notch faster than the default delay doesn't open it")
    func passingPointerDoesNotOpen() {
        var tray = TrayMachine()
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(0.1)))
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.3)))
        #expect(tray.phase == .closed)
    }

    @Test("Hover with no delay opens at once")
    func hoverOpensImmediately() {
        var tray = machine()
        tray.handle(.pointerEntered, now: Self.now)
        #expect(tray.phase == .open)
        #expect(tray.isOpen)
        #expect(tray.deadline == nil)
    }

    @Test("Hover with a delay waits for the timer, and an early timer does nothing")
    func hoverWithDelay() {
        var tray = machine(hoverDelay: 0.5)
        tray.handle(.pointerEntered, now: Self.now)
        let due = Self.now.advanced(by: .seconds(0.5))
        #expect(tray.phase == .opening(at: due))
        #expect(tray.deadline == due)
        #expect(!tray.isOpen)

        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.49)))
        #expect(tray.phase == .opening(at: due))

        // Entering again while opening doesn't restart the delay.
        tray.handle(.pointerEntered, now: Self.now.advanced(by: .seconds(0.3)))
        #expect(tray.phase == .opening(at: due))

        tray.handle(.timerFired, now: due)
        #expect(tray.phase == .open)
        #expect(tray.deadline == nil)
    }

    @Test("A late timer still opens")
    func lateTimerOpens() {
        var tray = machine(hoverDelay: 0.5)
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(3)))
        #expect(tray.phase == .open)
    }

    @Test("Leaving while opening cancels")
    func exitWhileOpeningCancels() {
        var tray = machine(hoverDelay: 0.5)
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(0.2)))
        #expect(tray.phase == .closed)
        #expect(tray.deadline == nil)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.5)))
        #expect(tray.phase == .closed)
    }

    @Test("Leaving while open starts the auto-hide delay")
    func exitWhileOpenStartsClosing() {
        var tray = machine(autoHideDelay: 0.4)
        tray.handle(.pointerEntered, now: Self.now)
        let left = Self.now.advanced(by: .seconds(2))
        tray.handle(.pointerExited, now: left)
        let due = left.advanced(by: .seconds(0.4))
        #expect(tray.phase == .closing(at: due))
        #expect(tray.deadline == due)
        #expect(tray.isOpen)

        tray.handle(.timerFired, now: left.advanced(by: .seconds(0.39)))
        #expect(tray.phase == .closing(at: due))

        tray.handle(.timerFired, now: due)
        #expect(tray.phase == .closed)
        #expect(!tray.isOpen)
        #expect(tray.deadline == nil)
    }

    @Test("Leaving while open with no auto-hide delay closes at once")
    func exitWithZeroAutoHide() {
        var tray = machine(autoHideDelay: 0)
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.pointerExited, now: Self.now)
        #expect(tray.phase == .closed)
        #expect(tray.deadline == nil)
    }

    @Test("Re-entering while closing reopens")
    func reenterWhileClosing() {
        var tray = machine(in: "closing")
        #expect(tray.deadline != nil)
        tray.handle(.pointerEntered, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(tray.phase == .open)
        #expect(tray.deadline == nil)
        // The cancelled deadline firing later changes nothing.
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(1)))
        #expect(tray.phase == .open)
    }

    @Test("Re-entering while closing reopens even with hover-to-open off")
    func reenterWhileClosingHoverOff() {
        var tray = machine(opensOnHover: false)
        tray.handle(.clicked, now: Self.now)
        tray.handle(.pointerExited, now: Self.now)
        tray.handle(.pointerEntered, now: Self.now)
        #expect(tray.phase == .open)
    }

    @Test("A click opens from closed or opening when click-to-open is on")
    func clickOpens() {
        var closed = machine()
        closed.handle(.clicked, now: Self.now)
        #expect(closed.phase == .open)

        var opening = machine(in: "opening")
        opening.handle(.clicked, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(opening.phase == .open)
        #expect(opening.deadline == nil)
    }

    @Test("A click closes an open or closing tray, even with click-to-open off", arguments: ["open", "closing"])
    func clickCloses(phase: String) {
        var tray = machine(in: phase)
        tray.settings.opensOnClick = false
        tray.handle(.clicked, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(tray.phase == .closed)
        #expect(tray.deadline == nil)
        #expect(!tray.isOpen)
    }

    @Test("Clicking toggles: open, closed, open again")
    func clickToggles() {
        var tray = machine(opensOnHover: false)
        tray.handle(.clicked, now: Self.now)
        #expect(tray.phase == .open)
        tray.handle(.clicked, now: Self.now)
        #expect(tray.phase == .closed)
        tray.handle(.clicked, now: Self.now)
        #expect(tray.phase == .open)
    }

    @Test("A click does nothing from closed or opening when click-to-open is off")
    func clickOff() {
        var closed = machine(opensOnClick: false)
        closed.handle(.clicked, now: Self.now)
        #expect(closed.phase == .closed)

        var opening = machine(hoverDelay: 0.5, opensOnClick: false)
        opening.handle(.pointerEntered, now: Self.now)
        opening.handle(.clicked, now: Self.now)
        #expect(opening.phase == .opening(at: Self.now.advanced(by: .seconds(0.5))))
    }

    @Test("With hover-to-open off, entering does nothing")
    func hoverDisabled() {
        var tray = machine(opensOnHover: false)
        tray.handle(.pointerEntered, now: Self.now)
        #expect(tray.phase == .closed)
        tray.handle(.clicked, now: Self.now)
        #expect(tray.phase == .open)
    }

    @Test("forceClose closes from every phase", arguments: ["closed", "opening", "open", "closing"])
    func forceCloseFromEveryPhase(phase: String) {
        var tray = machine(in: phase)
        tray.handle(.forceClose, now: Self.now)
        #expect(tray.phase == .closed)
        #expect(tray.deadline == nil)
        #expect(!tray.isOpen)
    }

    @Test("The test phases are what they say")
    func phaseFixtures() {
        #expect(machine(in: "closed").phase == .closed)
        #expect(machine(in: "opening").phase == .opening(at: Self.now.advanced(by: .seconds(0.5))))
        #expect(machine(in: "open").phase == .open)
        #expect(machine(in: "closing").phase == .closing(at: Self.now.advanced(by: .seconds(0.4))))
    }

    @Test("Events that don't apply change nothing")
    func irrelevantEvents() {
        var closed = machine()
        closed.handle(.pointerExited, now: Self.now)
        closed.handle(.timerFired, now: Self.now)
        #expect(closed.phase == .closed)

        var open = machine(in: "open")
        open.handle(.pointerEntered, now: Self.now)
        open.handle(.timerFired, now: Self.now.advanced(by: .seconds(10)))
        #expect(open.phase == .open)

        var closing = machine(in: "closing")
        let before = closing.phase
        closing.handle(.pointerExited, now: Self.now.advanced(by: .seconds(0.2)))
        #expect(closing.phase == before)
    }

    @Test("Changing settings applies to the next event")
    func settingsChange() {
        var tray = machine()
        tray.settings.hoverDelay = 1
        tray.handle(.pointerEntered, now: Self.now)
        #expect(tray.deadline == Self.now.advanced(by: .seconds(1)))
    }

    @Test("A requested open opens from every phase, even with hover and click opening off", arguments: ["closed", "opening", "open", "closing"])
    func requestOpenOpens(phase: String) {
        var tray = machine(in: phase)
        tray.settings = .init(opensOnHover: false, opensOnClick: false)
        tray.handle(.requestOpen, now: Self.now)
        #expect(tray.phase == .open)
        #expect(tray.deadline == nil)
    }

    @Test("A brief open closes after its hold when the pointer never came in", arguments: ["closed", "opening", "open", "closing"])
    func briefOpenCloses(phase: String) {
        var tray = machine(in: phase)
        tray.settings = .init(opensOnHover: false, opensOnClick: false, autoHideDelay: 0.4)
        tray.handle(.requestOpenBriefly(seconds: 5), now: Self.now)
        #expect(tray.isOpen)
        #expect(tray.deadline == Self.now.advanced(by: .seconds(5)))

        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(1)))
        #expect(tray.isOpen, "a pointer that never came in can't leave")
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(4)))
        #expect(tray.isOpen, "not before the hold ends")
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(5)))
        #expect(tray.phase == .closed)
        #expect(!tray.awaitsPointer)
    }

    @Test("The pointer coming into a brief open keeps it open, then it closes as a hovered tray does")
    func briefOpenKeptByThePointer() {
        var tray = machine()
        tray.settings = .init(autoHideDelay: 0.4)
        tray.handle(.requestOpenBriefly(seconds: 5), now: Self.now)
        tray.handle(.pointerEntered, now: Self.now.advanced(by: .seconds(1)))
        #expect(tray.phase == .open)
        #expect(tray.deadline == nil, "the hold ends with the pointer inside")
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(6)))
        #expect(tray.phase == .open)
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(7)))
        #expect(tray.deadline == Self.now.advanced(by: .seconds(7)).advanced(by: .seconds(0.4)))
    }

    @Test("A brief open of no length stays open until closed, as a requested open does")
    func briefOpenOfNoLength() {
        for seconds in [0, -1, .infinity, .nan] as [TimeInterval] {
            var tray = machine()
            tray.handle(.requestOpenBriefly(seconds: seconds), now: Self.now)
            #expect(tray.phase == .open)
            #expect(tray.deadline == nil)
        }
        #expect(TrayMachine.Event.requestOpenBriefly(seconds: 5).opensOnPurpose)
        #expect(TrayMachine.Event.requestOpen.opensOnPurpose)
        #expect(!TrayMachine.Event.clicked.opensOnPurpose)
    }

    // MARK: Previews (NS-SURF-018)

    @Test("Resting on a live activity shows its preview at the rest delay, then opens at 0.6 s with hover-to-open on")
    func previewThenOpen() {
        var tray = previewing()
        tray.handle(.pointerEntered, now: Self.now)
        #expect(!tray.isPreviewing && !tray.isOpen)
        #expect(tray.deadline == Self.now.advanced(by: .seconds(0.3)))
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.3)))
        #expect(tray.isPreviewing)
        #expect(tray.deadline == Self.now.advanced(by: .seconds(TrayMachine.Settings.previewOpenDelay)))
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.6)))
        #expect(tray.isOpen && !tray.isPreviewing, "a user who chose hover-to-open still gets it")
    }

    @Test("Without hover-to-open, the preview stays until the pointer leaves or a click opens the tray")
    func previewWithoutHoverOpen() {
        var tray = previewing(opensOnHover: false)
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.3)))
        #expect(tray.isPreviewing)
        #expect(tray.deadline == nil)
        tray.handle(.clicked, now: Self.now.advanced(by: .seconds(5)))
        #expect(tray.isOpen)

        var left = previewing(opensOnHover: false)
        left.handle(.pointerEntered, now: Self.now)
        left.handle(.timerFired, now: Self.now.advanced(by: .seconds(0.3)))
        left.handle(.pointerExited, now: Self.now.advanced(by: .seconds(1)))
        #expect(left.phase == .closed, "leaving ends it")
    }

    @Test("Leaving before the preview shows ends it; nothing to preview opens as before")
    func previewPendingAndUnavailable() {
        var tray = previewing()
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(tray.phase == .closed)

        var nothing = previewing()
        nothing.canPreview = false
        nothing.handle(.pointerEntered, now: Self.now)
        #expect(nothing.phase == .opening(at: Self.now.advanced(by: .seconds(0.3))), "hover-to-open as always")

        var off = machine(hoverDelay: 0.3)
        off.canPreview = true
        off.handle(.pointerEntered, now: Self.now)
        #expect(off.phase == .opening(at: Self.now.advanced(by: .seconds(0.3))), "the setting off")
    }

    @Test("A long hover delay opens with the preview, and the Debug request shows it with no pointer")
    func longDelayAndRequest() {
        var tray = previewing(hoverDelay: 1)
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(1)))
        #expect(tray.isOpen, "the open time is at least the hover delay, so it opens then")

        var requested = previewing()
        requested.handle(.requestPreview, now: Self.now)
        #expect(requested.isPreviewing && requested.deadline == nil)
        requested.handle(.forceClose, now: Self.now)
        #expect(requested.phase == .closed)
        var unavailable = machine()
        unavailable.handle(.requestPreview, now: Self.now)
        #expect(unavailable.phase == .closed, "nothing to preview")
    }

    // MARK: Drags

    @Test("A drag opens the tray from every phase, even with hover and click opening off", arguments: ["closed", "opening", "open", "closing"])
    func dragOpens(phase: String) {
        var tray = machine(in: phase)
        tray.settings = .init(opensOnHover: false, opensOnClick: false)
        tray.handle(.dragEntered, now: Self.now)
        #expect(tray.phase == .open)
        #expect(tray.isDragging)
        #expect(tray.deadline == nil)
    }

    @Test("While a drag is over the notch, the pointer leaving and the timer don't close the tray")
    func dragHoldsOpen() {
        var tray = machine(autoHideDelay: 0.4)
        tray.handle(.dragEntered, now: Self.now)
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(tray.phase == .open)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(10)))
        #expect(tray.phase == .open)
        #expect(tray.isDragging)
    }

    @Test("A drag leaving starts the auto-hide countdown, as the pointer leaving does")
    func dragExitStartsClosing() {
        var tray = machine(autoHideDelay: 0.4)
        tray.handle(.dragEntered, now: Self.now)
        let left = Self.now.advanced(by: .seconds(1))
        tray.handle(.dragExited, now: left)
        #expect(!tray.isDragging)
        #expect(tray.phase == .closing(at: left.advanced(by: .seconds(0.4))))

        tray.handle(.timerFired, now: left.advanced(by: .seconds(0.4)))
        #expect(tray.phase == .closed)
    }

    @Test("A drag leaving with no auto-hide delay closes at once")
    func dragExitWithZeroAutoHide() {
        var tray = machine(autoHideDelay: 0)
        tray.handle(.dragEntered, now: Self.now)
        tray.handle(.dragExited, now: Self.now)
        #expect(tray.phase == .closed)
        #expect(!tray.isDragging)
    }

    @Test("Once the drag has left, the pointer leaving closes the tray again")
    func pointerExitAfterDrag() {
        var tray = machine(autoHideDelay: 0)
        tray.handle(.dragEntered, now: Self.now)
        tray.handle(.dragExited, now: Self.now)
        tray.handle(.pointerEntered, now: Self.now)
        #expect(tray.phase == .open)
        tray.handle(.pointerExited, now: Self.now)
        #expect(tray.phase == .closed)
    }

    @Test("forceClose ends the drag hold too")
    func forceCloseClearsDrag() {
        var tray = machine(autoHideDelay: 0)
        tray.handle(.dragEntered, now: Self.now)
        tray.handle(.forceClose, now: Self.now)
        #expect(tray.phase == .closed)
        #expect(!tray.isDragging)

        // With the drag hold gone, the pointer's coming and going closes the tray again.
        tray.handle(.clicked, now: Self.now)
        tray.handle(.pointerEntered, now: Self.now)
        tray.handle(.pointerExited, now: Self.now)
        #expect(tray.phase == .closed)
    }

    @Test("A requested open during a drag keeps the drag hold")
    func requestOpenKeepsDrag() {
        var tray = machine()
        tray.handle(.dragEntered, now: Self.now)
        tray.handle(.requestOpen, now: Self.now)
        #expect(tray.isDragging)
        tray.handle(.pointerExited, now: Self.now)
        #expect(tray.phase == .open)
    }

    @Test("A tray opened on purpose stays open until the pointer has been inside and left")
    func deliberateOpenWaitsForThePointer() {
        var tray = machine(autoHideDelay: 0)
        tray.handle(.requestOpen, now: Self.now)
        #expect(tray.awaitsPointer)
        tray.handle(.pointerExited, now: Self.now)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(10)))
        #expect(tray.phase == .open, "A pointer that never arrived can't close it")
        tray.handle(.pointerEntered, now: Self.now)
        #expect(!tray.awaitsPointer)
        tray.handle(.pointerExited, now: Self.now)
        #expect(tray.phase == .closed)
    }

    @Test("A tray a click opened stays open as the pointer leaves, until it comes back and leaves", arguments: ["closed", "opening"])
    func clickOpenWaitsForThePointer(phase: String) {
        var tray = machine(in: phase)
        tray.settings.autoHideDelay = 0
        tray.handle(.clicked, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(tray.phase == .open)
        #expect(tray.awaitsPointer)
        // The pointer leaves the place it clicked: the tray stays, with nothing counting down.
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(0.2)))
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(10)))
        #expect(tray.phase == .open)
        #expect(tray.deadline == nil)
        // Back over the tray, then away: now it closes, as a tray opened on purpose does.
        tray.handle(.pointerEntered, now: Self.now.advanced(by: .seconds(11)))
        tray.handle(.pointerExited, now: Self.now.advanced(by: .seconds(12)))
        #expect(tray.phase == .closed)
        #expect(!tray.awaitsPointer)
    }

    @Test("A click that closes the tray, or does nothing, leaves no deliberate open behind")
    func clickThatDoesntOpenLeavesNoHold() {
        var open = machine(in: "open")
        open.handle(.clicked, now: Self.now.advanced(by: .seconds(0.1)))
        #expect(open.phase == .closed)
        #expect(!open.awaitsPointer)
        var off = machine()
        off.settings.opensOnClick = false
        off.handle(.clicked, now: Self.now)
        #expect(off.phase == .closed)
        #expect(!off.awaitsPointer)
    }

    @Test("A click or forceClose ends a deliberate open")
    func deliberateOpenCloses() {
        var tray = machine()
        tray.handle(.requestOpen, now: Self.now)
        tray.handle(.clicked, now: Self.now)
        #expect(tray.phase == .closed)
        #expect(!tray.awaitsPointer)
        tray.handle(.requestOpen, now: Self.now)
        tray.handle(.forceClose, now: Self.now)
        #expect(tray.phase == .closed)
        #expect(!tray.awaitsPointer)
    }

    @Test("A drag leaving a tray opened on purpose leaves it open with no deadline, timer or not")
    func deliberateOpenThenDragExit() {
        var tray = machine()
        tray.handle(.requestOpen, now: Self.now)
        tray.handle(.dragExited, now: Self.now)
        #expect(tray.phase == .open)
        #expect(!tray.isDragging)
        #expect(tray.deadline == nil)
        for second in 1 ... 3 {
            tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(Double(second))))
            #expect(tray.phase == .open)
            #expect(tray.deadline == nil, "Nothing for the owner's timer to fire at")
        }
    }

    @Test("A drag entering and leaving a tray opened on purpose leaves it open")
    func deliberateOpenThenDragPasses() {
        var tray = machine()
        tray.handle(.requestOpen, now: Self.now)
        tray.handle(.dragEntered, now: Self.now)
        #expect(tray.isDragging)
        tray.handle(.dragExited, now: Self.now)
        tray.handle(.timerFired, now: Self.now.advanced(by: .seconds(1)))
        #expect(tray.phase == .open)
        #expect(!tray.isDragging)
        #expect(tray.awaitsPointer)
        #expect(tray.deadline == nil)
    }

    @Test("A past-deadline timer always closes a closing tray")
    func pastDeadlineCloses() {
        // Closing after a hover, and closing after a drag that the pointer had followed in.
        var hovered = machine(in: "closing")
        hovered.handle(.timerFired, now: Self.now.advanced(by: .seconds(1)))
        #expect(hovered.phase == .closed)
        var dragged = machine()
        dragged.handle(.dragEntered, now: Self.now)
        dragged.handle(.dragExited, now: Self.now)
        #expect(dragged.deadline != nil)
        dragged.handle(.timerFired, now: Self.now.advanced(by: .seconds(1)))
        #expect(dragged.phase == .closed)
        #expect(dragged.deadline == nil)
    }
}
