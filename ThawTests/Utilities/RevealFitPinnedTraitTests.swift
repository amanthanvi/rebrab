//
//  RevealFitPinnedTraitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw
import Testing

@MainActor
@Suite("A pinned reveal never draws the Rebrab Bar")
struct RevealFitPinnedTraitTests {
    private func inTraitScope(_ body: @escaping @Sendable () async throws -> Void) async throws {
        try await RevealFitPinnedTrait().provideScope(for: #require(Test.current), testCase: nil, performing: body)
    }

    @Test("Inside the scope reaching the Rebrab Bar is a recorded failure")
    func rebrabBarIsAFailure() async throws {
        try await inTraitScope {
            await withKnownIssue("the reveal opened the Rebrab Bar") {
                await MainActor.run {
                    let open = MenuBarSection.rebrabBarForTesting
                    #expect(open != nil)
                    open?(.hidden)
                }
            }
        }
    }

    @Test("Outside the scope the hook is as the test left it")
    func scopeEnds() async throws {
        try await inTraitScope {}
        #expect(MenuBarSection.rebrabBarForTesting == nil)
    }
}
