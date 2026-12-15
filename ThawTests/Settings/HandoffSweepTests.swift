//
//  HandoffSweepTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import Thaw

/// #428 PR 3a: the launch sweep removes only the generation directories of hosts that have quit, as release would, in a
/// scratch root (never the real temporary folder's).
@MainActor
@Suite("Settings link handoff sweep", .serialized, .windowsOffDesktop)
struct HandoffSweepTests {
    private let scratch: HandoffScratch

    init() throws {
        scratch = try HandoffScratch()
    }

    /// A generation directory as a host with pid left it, holding an import file.
    private func leftBehind(pid: pid_t) throws -> URL {
        let made = try HandoffDirectory.create(root: scratch.root, hostPID: pid)
        let leaf = scratch.leaf(made.leafName)
        scratch.file(leaf.appendingPathComponent(HandoffDirectory.fileName(UUID())))
        return leaf
    }

    @Test("A dead host's directory goes; a live host's and this process's stay")
    func removesOnlyDeadHosts() throws {
        let dead = try leftBehind(pid: 4001), live = try leftBehind(pid: 4002), own = try leftBehind(pid: 4003)
        let removed = HandoffDirectory.sweep(root: scratch.root, currentPID: 4003, isAlive: { $0 == 4002 })
        #expect(removed == 1)
        #expect(!scratch.exists(dead) && scratch.exists(live) && scratch.exists(own))
    }

    @Test("A malformed name, a symlink, a directory open to others and one holding a foreign entry stay")
    func keepsWhatIsntAHandoffDirectory() throws {
        mkdir(scratch.parent.path, 0o700)
        let token = UUID().uuidString
        let malformed = scratch.leaf("04001-\(token)")
        mkdir(malformed.path, 0o700)
        let lowercase = scratch.leaf("4001-\(token.lowercased())")
        mkdir(lowercase.path, 0o700)
        let elsewhere = scratch.root.appendingPathComponent("elsewhere")
        mkdir(elsewhere.path, 0o700)
        let linked = scratch.leaf("4001-\(UUID().uuidString)")
        symlink(elsewhere.path, linked.path)
        let open = try leftBehind(pid: 4001)
        chmod(open.path, 0o755)
        let foreign = try leftBehind(pid: 4001)
        let notes = scratch.file(foreign.appendingPathComponent("notes.txt"))
        #expect(HandoffDirectory.sweep(root: scratch.root, currentPID: 1, isAlive: { _ in false }) == 0)
        for kept in [malformed, lowercase, linked, open, foreign, notes] {
            #expect(scratch.exists(kept), "\(kept.lastPathComponent)")
        }
        #expect(scratch.exists(elsewhere))
    }

    @Test("A directory replaced between the sweep's open and its removal stays")
    func replacementBeforeRemovalStays() throws {
        let dead = try leftBehind(pid: 4001)
        let removed = HandoffDirectory.sweep(root: scratch.root, currentPID: 1, isAlive: { _ in false }, beforeRemoving: { _, name in
            scratch.replaceWithAcceptableDirectory(scratch.leaf(name))
        })
        #expect(removed == 0)
        #expect(scratch.exists(dead), "the replacement, an empty 0700 directory of ours, stays")
    }

    @Test("A missing parent is a no-op, and the sweep doesn't create it")
    func missingParentIsANoOp() {
        #expect(HandoffDirectory.sweep(root: scratch.root, currentPID: 1, isAlive: { _ in false }) == 0)
        #expect(!scratch.exists(scratch.parent))
    }
}
