//
//  ScratchDefaultsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The scratch store's guard: a write another test makes to it is kept, so the trait can fail the test that held it.
@MainActor
@Suite("Scratch defaults")
struct ScratchDefaultsTests {
    @Test("A scratch store keeps who writes it: its own test's keys, and each key another test wrote, once per writer")
    func scratchStoreKeepsItsWriters() throws {
        let name = ScratchDefaults.name("ScratchDefaultsTests")
        defer { ScratchDefaults.remove(name) }
        let store = try #require(ScratchStore(suiteName: name))
        store.writer = { .own }
        store.set(Data([1]), forKey: SwapMemory.defaultsKey)
        store.writer = { .none }
        store.set(Data([1]), forKey: "observer")
        #expect(store.writes.foreign.isEmpty && store.writes.clashes.isEmpty, "its own test's writes, and an observer's")
        store.writer = { .other("another test") }
        store.set(Data([2]), forKey: SwapMemory.defaultsKey)
        store.removeObject(forKey: "other")
        store.removeObject(forKey: "other")
        #expect(store.writes.foreign == ["\(SwapMemory.defaultsKey), by “another test”", "other, by “another test”"])
        #expect(store.writes.clashes == ["\(SwapMemory.defaultsKey), by “another test”"], "the swap memory its own test wrote")
        #expect(store.data(forKey: SwapMemory.defaultsKey) == Data([2]), "the write itself goes through")
    }

    @Test("A store installed for a test notes no write of that test's own", .scratchDefaults)
    func installedStoreIsTheTests() throws {
        let store = try #require(Defaults.store as? ScratchStore)
        Defaults.store.set(Data([3]), forKey: "own")
        #expect(store.writer() == .own && store.writes.clashes.isEmpty && ScratchDefaults.isInstalled)
    }
}

/// A test with the trait, in a suite with it, holds the gate once: the gate isn't reentrant, so taking it twice would
/// stop every scratch-store test behind it (seen once a suite whose tests had the trait took it as well).
@MainActor
@Suite("Scratch defaults, nested", .scratchDefaults)
struct NestedScratchDefaultsTests {
    @Test("The trait on a test and its suite installs one store, and the test runs", .scratchDefaults)
    func nestedTraitInstallsOneStore() throws {
        #expect(ScratchDefaults.installedCount == 1)
        let store = try #require(Defaults.store as? ScratchStore)
        #expect(store.writer() == .own)
    }
}
