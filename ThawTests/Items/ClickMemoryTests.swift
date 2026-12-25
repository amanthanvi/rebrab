//
//  ClickMemoryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@Suite("A repeated click goes the other way")
struct ClickMemoryTests {
    private static let item = OpenMethodIdentity(key: "com.example.app:Item-0", appVersion: "12")

    /// An app and the way its item is clicked first.
    struct App: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let starts: ConcealedItemOpenMethod
        /// Whether a press, and a real click, does anything.
        let answersPress: Bool, answersClick: Bool
        /// Whether what it does can be seen. A panel's second click closes it, which can't.
        var isSeen = false, isPanel = false
        var listsMenu = false, isRightClick = false
    }

    /// One item over a run of clicks.
    private struct Run {
        let app: App
        var memory = ClickMemory()
        var isOpen = false
        var now = ContinuousClock.now

        /// Clicks the item, sending the way that wasn't planned when isStandIn, and returns the way and whether it did anything.
        mutating func click(isRepeat: Bool, isStandIn: Bool = false) -> (method: ConcealedItemOpenMethod, worked: Bool) {
            now += isRepeat ? .seconds(9) : .seconds(10)
            let key = ClickMemory.Key(item: ClickMemoryTests.item, isRightClick: app.isRightClick)
            var method = app.starts
            if let known = memory.method(for: key, now: now) {
                method = known
            } else if app.listsMenu {
                memory.expectMenu(for: key, now: now)
            }
            if isStandIn { method = method.isPress ? .revealAndClick : .pressInPlace }
            let worked = method.isPress ? app.answersPress : app.answersClick
            if worked { isOpen.toggle() }
            let seen = worked && app.isSeen && (isOpen || !app.isPanel)
            if !isStandIn { memory.note(method, seen: seen, isLearned: false, for: key, now: now) }
            return (method, worked)
        }
    }

    private static let click = ConcealedItemOpenMethod.revealAndClick, press = ConcealedItemOpenMethod.pressInPlace
    private static let menu = ConcealedItemOpenMethod.showMenuInPlace

    private static let ignoresPresses = App(
        testDescription: "a toggle that ignores presses", starts: click, answersPress: false, answersClick: true
    )
    private static let ignoresClicks = App(
        testDescription: "a toggle that ignores clicks", starts: click, answersPress: true, answersClick: false
    )
    private static let electronToggle = App(
        testDescription: "an Electron toggle", starts: press, answersPress: true, answersClick: false
    )
    private static let electronPanel = App(
        testDescription: "an Electron panel that ignores presses",
        starts: press,
        answersPress: false,
        answersClick: true,
        isSeen: true,
        isPanel: true
    )
    private static let listedMenu = App(
        testDescription: "an app that lists a menu and ignores presses",
        starts: press,
        answersPress: false,
        answersClick: true,
        isSeen: true,
        listsMenu: true
    )
    private static let rightMenu = App(
        testDescription: "a right click whose menu never shows in place",
        starts: menu,
        answersPress: false,
        answersClick: true,
        isSeen: true,
        isRightClick: true
    )
    private static let apps = [ignoresPresses, ignoresClicks, electronToggle, electronPanel, listedMenu, rightMenu]

    @Test("Whatever happened before, a person who keeps clicking gets a working click by the third", arguments: apps)
    func noAppIsGivenUp(app: App) {
        var states = [Run(app: app)]
        for _ in 0 ..< 5 {
            states = states.flatMap { state in
                [(true, false), (false, false), (true, true), (false, true)].map { isRepeat, isStandIn in
                    var next = state
                    _ = next.click(isRepeat: isRepeat, isStandIn: isStandIn)
                    return next
                }
            }
            for state in states {
                var run = state
                let worked = (0 ..< 3).contains { _ in run.click(isRepeat: true).worked }
                #expect(worked)
            }
        }
    }

    @Test("After a pause, an app that answers the way it started with never gets the other", arguments: [ignoresPresses, electronToggle])
    func aPauseGoesBack(app: App) {
        var run = Run(app: app)
        for isRepeat in [true, true, true, true, true, true] {
            _ = run.click(isRepeat: isRepeat)
            var paused = run
            for _ in 0 ..< 3 {
                #expect(paused.click(isRepeat: false).worked)
            }
        }
    }

    @Test("A press that should have shown a menu gives way however long the person waits", arguments: [listedMenu, rightMenu])
    func anExpectedMenuNeedsNoRepeat(app: App) {
        var run = Run(app: app)
        #expect(run.click(isRepeat: false).method == app.starts)
        for _ in 0 ..< 4 {
            #expect(run.click(isRepeat: false).method == Self.click)
        }
    }

    @Test("Opening and closing a panel quickly keeps the way that opened it", arguments: [click, press])
    func aPanelKeepsItsWay(way: ConcealedItemOpenMethod) {
        let app = App(testDescription: "", starts: way, answersPress: true, answersClick: true, isSeen: true, isPanel: true)
        var run = Run(app: app)
        for _ in 0 ..< 6 {
            #expect(run.click(isRepeat: true).method == way)
        }
    }

    @Test("A method learned in an earlier session gets two quick clicks before the other is tried")
    func aLearnedMethodIsTrusted() {
        var memory = ClickMemory()
        let key = ClickMemory.Key(item: Self.item), now = ContinuousClock.now
        memory.note(.revealAndPress, seen: false, isLearned: true, for: key, now: now)
        #expect(memory.method(for: key, now: now) == .revealAndPress)
        memory.note(.revealAndPress, seen: false, isLearned: true, for: key, now: now)
        #expect(memory.method(for: key, now: now) == .revealAndClick)
    }

    @Test("Items, app versions and buttons are remembered apart")
    func keysAreSeparate() {
        var memory = ClickMemory()
        let now = ContinuousClock.now
        memory.note(.revealAndClick, seen: false, isLearned: false, for: .init(item: Self.item), now: now)
        #expect(memory.method(for: .init(item: Self.item), now: now) == .pressInPlace)
        #expect(memory.method(for: .init(item: Self.item, isRightClick: true), now: now) == nil)
        #expect(memory.method(for: .init(item: OpenMethodIdentity(key: Self.item.key, appVersion: "13")), now: now) == nil)
        #expect(memory.method(for: .init(item: OpenMethodIdentity(key: "com.example.other:Item-0", appVersion: "12")), now: now) == nil)
    }
}
