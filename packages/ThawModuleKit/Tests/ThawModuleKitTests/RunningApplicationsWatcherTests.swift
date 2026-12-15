//
//  RunningApplicationsWatcherTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@MainActor
@Suite("Starts and quits read from the running list (#210)")
struct RunningApplicationsWatcherTests {
    private typealias Process = RunningApplicationsWatcher.Process
    private let menuBarApp = Process(pid: 40, bundleIdentifier: "com.example.menubar")
    private let regularApp = Process(pid: 30, bundleIdentifier: "com.example.regular")
    private let helper = Process(pid: 50, bundleIdentifier: nil)

    @Test("What started and what quit, each in process ID order")
    func changes() {
        let (launched, quit) = RunningApplicationsWatcher.changes(from: [regularApp, helper], to: [menuBarApp, helper])
        #expect(launched == [menuBarApp] && quit == [regularApp])
        let same = RunningApplicationsWatcher.changes(from: [regularApp], to: [regularApp])
        #expect(same.launched.isEmpty && same.quit.isEmpty)
        let both = RunningApplicationsWatcher.changes(from: [], to: [menuBarApp, regularApp])
        #expect(both.launched == [regularApp, menuBarApp], "sorted by process ID")
    }

    @Test("Each refresh reports against the last list, and stays quiet when nothing changed")
    func refreshReportsTheDifference() {
        var lists: [Set<Process>] = [[regularApp], [regularApp, menuBarApp], [regularApp, menuBarApp], [regularApp]]
        var reports: [(launched: [Process], quit: [Process])] = []
        let watcher = RunningApplicationsWatcher(read: { lists.removeFirst() }, onChange: { reports.append(($0, $1)) })
        watcher.start()
        #expect(watcher.isWatching)
        watcher.refresh() // the menu bar app started
        watcher.refresh() // nothing changed
        watcher.refresh() // it quit
        watcher.stop()
        #expect(!watcher.isWatching)
        #expect(reports.count == 2)
        #expect(reports.first?.launched == [menuBarApp] && reports.first?.quit == [])
        #expect(reports.last?.launched == [] && reports.last?.quit == [menuBarApp])
    }
}
