//
//  RevealFitPinnedTraitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw
import Testing

/// The trait's scope, checked where the live bar can't change the answer: an outer scope plays a Mac whose overflow is
/// active, and the trait's scope has to win over it.
@MainActor
@Suite("A pinned reveal fit holds whatever the bar's overflow is")
struct RevealFitPinnedTraitTests {
    private static let activeOverflow = RevealCapacity(available: nil, answer: .active(controls: []), nativeOverflow: true)

    private func inTraitScope(_ body: @escaping @Sendable () async throws -> Void) async throws {
        try await RevealFitPinnedTrait().provideScope(for: #require(Test.current), testCase: nil, performing: body)
    }

    @Test("Inside the scope a reveal fits inline, over an overflow the outer scope says is active")
    func capacityIsPinned() async throws {
        try await MenuBarSection.$capacityForTesting.withValue(Self.activeOverflow) {
            #expect(MenuBarSection.capacityForTesting?.nativeOverflow == true, "the outer scope plays an active overflow")
            try await inTraitScope {
                let capacity = await MainActor.run { MenuBarSection.capacityForTesting }
                #expect(capacity == RevealCapacity(available: 4000, answer: .inactive, nativeOverflow: false))
            }
        }
    }

    @Test("Inside the scope the Rebrab Bar is never drawn: reaching it is a recorded failure")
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

    @Test("Outside the scope the hooks are as the test left them")
    func scopeEnds() async throws {
        try await inTraitScope {}
        #expect(MenuBarSection.capacityForTesting == nil)
        #expect(MenuBarSection.rebrabBarForTesting == nil)
    }
}
