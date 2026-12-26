//
//  TriggerIconReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os.lock
import Testing
@testable import Thaw

/// The Screen Recording read before and after an icon sample: off the main thread, one at a time, with the verdicts it
/// had on it, and dropped when the sample isn't wanted any more by the time it answers.
@MainActor
@Suite("Icon samples read the grant off the main thread")
struct TriggerIconReadTests {
    /// macOS's answer, held back until release() when it's told to wait.
    private final class Answer: Sendable {
        private struct State { var granted = true, started = 0, onMain = 0, out = 0, most = 0 }
        private let state: OSAllocatedUnfairLock<State>
        private let gate: DispatchSemaphore?

        init(granted: Bool = true, waits: Bool = false) {
            state = OSAllocatedUnfairLock(initialState: State(granted: granted))
            gate = waits ? DispatchSemaphore(value: 0) : nil
        }

        var started: Int { state.withLock { $0.started } }
        var onMain: Int { state.withLock { $0.onMain } }
        var most: Int { state.withLock { $0.most } }

        nonisolated func read() -> Bool {
            state.withLock {
                $0.started += 1
                $0.onMain += pthread_main_np() == 0 ? 0 : 1
                $0.out += 1
                $0.most = max($0.most, $0.out)
            }
            _ = gate?.wait(timeout: .now() + 5)
            return state.withLock {
                $0.out -= 1
                return $0.granted
            }
        }

        nonisolated func release() { gate?.signal() }
    }

    private func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0 ..< 300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    @Test("The verdict is the one of the three checks in order, each asked only when those before it hold", arguments: [true, false], [true, false])
    func verdicts(wanted: Bool, granted: Bool) async {
        for onScreen in [true, false] {
            let answer = Answer(granted: granted)
            var barChecks = 0
            let verdict = await TriggerIconReader.mayRead(
                grant: TriggerIconGrant { answer.read() },
                isWanted: { wanted },
                isBarOnScreen: {
                    barChecks += 1
                    return onScreen
                }
            )
            #expect(verdict == (wanted && granted && onScreen))
            #expect(answer.started == (wanted ? 1 : 0))
            #expect(barChecks == (wanted && granted ? 1 : 0))
            #expect(answer.onMain == 0)
        }
    }

    @Test("Triggers switched off, or Zen, during the read: the late answer is dropped")
    func noLongerWanted() async throws {
        let answer = Answer(waits: true)
        var wanted = true
        let sample = Task {
            await TriggerIconReader.mayRead(grant: TriggerIconGrant { answer.read() }, isWanted: { wanted }, isBarOnScreen: { true })
        }
        try await until { answer.started == 1 }
        wanted = false
        answer.release()
        #expect(await !sample.value)
    }

    @Test("Samples stopped by a changed rule while one read is out never start theirs, and no two are out at once")
    func oneAtATime() async throws {
        let answer = Answer(waits: true)
        let grant = TriggerIconGrant { answer.read() }
        let samples = (0 ..< 5).map { _ in
            Task { await TriggerIconReader.mayRead(grant: grant, isWanted: { !Task.isCancelled }, isBarOnScreen: { true }) }
        }
        try await until { answer.started == 1 }
        try await Task.sleep(for: .milliseconds(20))
        // Each change of the rule stops the sample before it; the last one stays.
        samples.dropLast().forEach { $0.cancel() }
        answer.release()
        answer.release()
        var verdicts: [Bool] = []
        for sample in samples { await verdicts.append(sample.value) }
        #expect(verdicts == [false, false, false, false, true])
        #expect(answer.started == 2 && answer.most == 1)
    }
}
