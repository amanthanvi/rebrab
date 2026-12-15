//
//  DeliveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import thawctl_cli

@Suite("rebrabctl delivery: the wait and what it says")
struct DeliveryTests {
    private final class Sleeps {
        var calls: [TimeInterval] = []
    }

    // MARK: Which commands wait

    @Test("The approved commands, authorize and the restore forward need their sender; the rest do not")
    func whichCommandsNeedTheSender() {
        for host in ["set", "toggle", "toggle-thawbar", "dump-items", "reveal-item", "authorize", "restore-per-app-hides"] {
            #expect(Delivery.needsSender(host: host), "\(host) needs its sender")
        }
        for host in ["toggle-hidden", "toggle-always-hidden", "search", "toggle-application-menus", "toggle-zen-mode", "toggle-layout-editor", "open-settings"] {
            #expect(!Delivery.needsSender(host: host), "\(host) does not")
        }
        #expect(!Delivery.needsSender(host: "unknown-host"))
    }

    @Test("Every command in the table is either needing its sender or listed as not needing it")
    func tableIsCovered() {
        let notNeeding: Set = ["toggle-hidden", "toggle-always-hidden", "search", "toggle-application-menus", "toggle-zen-mode", "toggle-layout-editor", "open-settings"]
        for command in Command.all {
            #expect(Delivery.needsSender(host: command.host) != notNeeding.contains(command.host), "\(command.name) is classified both ways or neither")
        }
    }

    // MARK: The wait

    @Test("A command that needs its sender stays alive for the linger once the URL was accepted")
    func lingers() {
        let sleeps = Sleeps()
        Delivery.wait(opened: true, needsSender: true) { sleeps.calls.append($0) }
        #expect(sleeps.calls == [Delivery.linger])
    }

    @Test("It never waits when the URL was not accepted, or when the command needs no sender")
    func doesNotLinger() {
        let sleeps = Sleeps()
        Delivery.wait(opened: false, needsSender: true) { sleeps.calls.append($0) }
        Delivery.wait(opened: true, needsSender: false) { sleeps.calls.append($0) }
        Delivery.wait(opened: false, needsSender: false) { sleeps.calls.append($0) }
        #expect(sleeps.calls.isEmpty)
    }

    @Test("The linger is a few seconds: long enough to be looked up, short enough not to hang")
    func lingerIsBounded() {
        #expect(Delivery.linger >= 2)
        #expect(Delivery.linger <= 10)
    }

    // MARK: What it says

    @Test("It says the URL was sent and that Rebrab will ask if needed, and never claims success")
    func messageForApprovedCommands() {
        let line = Delivery.message(url: "rebrab://authorize", opened: true, needsSender: true)
        #expect(line == "sent: rebrab://authorize; Rebrab will ask for approval if needed")
        for word in ["success", "done", "approved", "authorized", "changed", "applied"] {
            #expect(!line.lowercased().contains(word), "the line must not say \(word)")
        }
    }

    @Test("A command that needs no approval says only that it was sent")
    func messageForOthers() {
        #expect(Delivery.message(url: "rebrab://search", opened: true, needsSender: false) == "sent: rebrab://search")
    }

    @Test("A URL LaunchServices did not accept is undeliverable, with no note")
    func messageWhenNotOpened() {
        #expect(Delivery.message(url: "rebrab://set", opened: false, needsSender: true) == "undeliverable: rebrab://set")
    }

    // MARK: Which build, and when to launch

    private func build(_ id: String, _ path: String = "/Applications/X.app") -> Delivery.RunningBuild {
        Delivery.RunningBuild(bundleIdentifier: id, bundleURL: URL(fileURLWithPath: path))
    }

    @Test("A command that needs its sender goes to the running release build, else the running Debug build")
    func targetPrefersRelease() {
        let release = build("com.amanthanvi.rebrab", "/Applications/Rebrab.app")
        let dev = build("com.amanthanvi.rebrab.dev", "/Applications/Rebrab Dev.app")
        #expect(Delivery.target(among: [dev, release]) == release)
        #expect(Delivery.target(among: [dev]) == dev)
        #expect(Delivery.target(among: [release]) == release)
    }

    @Test("Nothing running, only other apps, and the unsigned test build are no target")
    func noTarget() {
        #expect(Delivery.target(among: []) == nil)
        #expect(Delivery.target(among: [build("com.apple.finder"), build("com.example.other")]) == nil)
        #expect(Delivery.target(among: [build("com.amanthanvi.rebrab-test")]) == nil)
        #expect(Delivery.target(among: [build("com.amanthanvi.rebrab.ctl")]) == nil)
    }

    @Test("Two processes of one build (the app and its Settings process) are still one target")
    func twoProcessesOneTarget() {
        let one = build("com.amanthanvi.rebrab.dev", "/Applications/Rebrab Dev.app")
        #expect(Delivery.target(among: [one, one]) == one)
    }

    @Test("Only a command that needs no sender may start Rebrab")
    func launchPolicy() {
        for host in ["search", "open-settings", "toggle-hidden", "toggle-always-hidden", "toggle-application-menus", "toggle-zen-mode", "toggle-layout-editor"] {
            #expect(Delivery.launchesWhenNotRunning(host: host), "\(host) may start Rebrab")
        }
        for host in ["set", "toggle", "toggle-thawbar", "dump-items", "reveal-item", "authorize", "restore-per-app-hides"] {
            #expect(!Delivery.launchesWhenNotRunning(host: host), "\(host) must not")
        }
    }

    @Test("Every command in the table is exactly one of: launches when not running, or needs a running build")
    func launchPolicyCoversTheTable() {
        for command in Command.all {
            #expect(Delivery.launchesWhenNotRunning(host: command.host) != Delivery.needsSender(host: command.host), "\(command.name)")
        }
    }

    @Test("Root is refused, and nobody else is")
    func rootIsRefused() {
        #expect(Delivery.refusesEffectiveUser(0))
        #expect(!Delivery.refusesEffectiveUser(501))
        #expect(!Delivery.refusesEffectiveUser(1))
        #expect(Delivery.rootRefusal.contains("root"))
        #expect(Delivery.rootRefusal.hasPrefix("rebrabctl:"))
    }

    @Test("The not-running line says so and says the command doesn't launch it")
    func notRunningLine() {
        #expect(Delivery.notRunningMessage.hasPrefix("not running:"))
        #expect(Delivery.notRunningMessage.contains("doesn't launch"))
    }
}
