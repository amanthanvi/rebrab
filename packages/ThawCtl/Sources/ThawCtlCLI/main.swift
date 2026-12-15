//
//  main.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

// Commands map directly to rebrab:// URLs dispatched by AppDelegate.handleURL.
// Keep business logic in the app so GUI, CLI, and Shortcuts share it.

import AppKit

// MARK: - Usage

/// Writes usage to standard error for invalid commands, or the supplied stream for explicit help.
private func printUsage(to output: FileHandle = .standardError) {
    var out = "Usage: rebrabctl <command> [args]\n\nCommands:\n"
    for command in Command.all {
        out += "  \(command.usage.padding(toLength: max(command.usage.count + 2, 52), withPad: " ", startingAt: 0))"
        out += command.needsAuth ? "(whitelist)\n" : "\n"
    }
    out += "\nSettings commands require prior authorization: rebrabctl authorize\n"
    out += "Reading settings needs an app that receives Rebrab's callback, such as RebrabCtl.\n"
    output.write(Data(out.utf8))
}

/// What an open's completion handler reported, read after it signals.
final class OpenResult: @unchecked Sendable {
    var delivered = false
}

// MARK: - Entry point

let arguments = Array(CommandLine.arguments.dropFirst())
let isHelpRequest = arguments == ["--help"] || arguments == ["-h"]
let status: Int32
do {
    guard let parsed = try parse(arguments) else {
        printUsage(to: isHelpRequest ? .standardOutput : .standardError)
        exit(isHelpRequest ? 0 : 64)
    }

    var components = URLComponents()
    components.scheme = "rebrab"
    components.host = parsed.host
    if !parsed.query.isEmpty {
        components.queryItems = parsed.query
    }
    guard let url = components.url else {
        FileHandle.standardError.write(Data("rebrabctl: failed to build URL\n".utf8))
        exit(70) // Software error.
    }

    // Success means LaunchServices accepted the URL, not that the action took effect; no delivery confirmation.
    // A request naming a build goes to that build's app: every build registers the rebrab scheme.
    let build = parsed.query.first { $0.name == "build" }?.value
    let needsSender = Delivery.needsSender(host: parsed.host)
    if Delivery.refusesEffectiveUser(geteuid()) {
        FileHandle.standardError.write(Data((Delivery.rootRefusal + "\n").utf8))
        exit(77) // No permission.
    }
    // A forward is for a running build; opening one that isn't would launch it.
    if let build, NSRunningApplication.runningApplications(withBundleIdentifier: build).isEmpty {
        print("not running: \(build)")
        exit(1)
    }
    // A command that needs its sender goes to the running signed build, never to whichever one LaunchServices
    // prefers, and never starts one. Commands that need no sender keep the plain open, which starts Rebrab.
    var targetURL = build.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.bundleURL }
    if targetURL == nil, needsSender {
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> Delivery.RunningBuild? in
            guard !app.isTerminated, let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
            return Delivery.RunningBuild(bundleIdentifier: id, bundleURL: url)
        }
        guard let target = Delivery.target(among: running) else {
            print(Delivery.notRunningMessage)
            exit(69) // Service unavailable.
        }
        targetURL = target.bundleURL
    }
    let opened: Bool
    if let targetURL {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = false
        let done = DispatchSemaphore(value: 0)
        let result = OpenResult()
        NSWorkspace.shared.open([url], withApplicationAt: targetURL, configuration: configuration) { app, _ in
            result.delivered = app != nil
            done.signal()
        }
        opened = done.wait(timeout: .now() + 5) == .success && result.delivered
    } else {
        opened = build == nil && NSWorkspace.shared.open(url)
    }
    // A command that needs its sender stays alive for a moment, so Rebrab can look the sender up (#133).
    Delivery.wait(opened: opened, needsSender: needsSender)
    print(Delivery.message(url: url.absoluteString, opened: opened, needsSender: needsSender))
    status = opened ? 0 : 1
} catch let error as ParseError {
    FileHandle.standardError.write(Data("rebrabctl: \(error)\n\n".utf8))
    printUsage()
    status = 64
}

exit(status)
