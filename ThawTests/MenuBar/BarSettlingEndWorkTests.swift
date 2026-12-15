//
//  BarSettlingEndWorkTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Observation
import Testing
@testable import Thaw

/// Once the bar has settled, the work owed afterwards runs to its end even if a new disturbance arrives
/// while it runs. That work re-applies the active profile, whose spacing wave reports itself here.
@MainActor
@Suite("Bar settling end work", .serialized, .scratchDefaults)
struct BarSettlingEndWorkTests {
    private func makeSettling(endWork: SettleEndWorkProbe) -> BarSettling {
        let settling = BarSettling(sleep: { _ in await Task.yield() }, minimumDuration: .zero)
        settling.attach(BarSettling.Host(
            awaitInitialRead: { /* Nothing cached to wait for. */ },
            sample: { BarSettling.Sample(managedCount: 2, hostReady: true) },
            didStart: { /* Nothing to call off. */ },
            didSettle: { _ in await endWork.run() }
        ))
        return settling
    }

    /// 2026-11-05: a profile re-applied at the end of the launch settle started a spacing preflight,
    /// which cancelled the settle's final cache passes, so the saved layout was not restored then.
    @Test("A spacing wave that relaunches nothing leaves the end work to finish")
    func noOpWaveDuringEndWork() async {
        let endWork = SettleEndWorkProbe()
        let settling = makeSettling(endWork: endWork)

        settling.note(.thawLaunched)
        await waitUntil {
            endWork.started
        } tracking: {
            _ = endWork.started
        }
        #expect(!settling.isSettling)

        settling.note(.spacingWaveStarted(cause: nil))
        settling.note(.spacingWaveEnded(cause: nil, outcome: .noOp))
        endWork.release()
        await waitUntil {
            endWork.finishedUncancelled != nil
        } tracking: {
            _ = endWork.finishedUncancelled
        }

        #expect(endWork.finishedUncancelled == true)
    }

    @Test("A wave that relaunches apps starts its own settle without cancelling the end work")
    func relaunchDuringEndWork() async {
        let endWork = SettleEndWorkProbe()
        let settling = makeSettling(endWork: endWork)

        settling.note(.displayChanged(label: "displayConnect"))
        await waitUntil {
            endWork.started
        } tracking: {
            _ = endWork.started
        }

        settling.note(.spacingWaveStarted(cause: nil))
        #expect(settling.isSettling)
        endWork.release()
        await waitUntil {
            endWork.finishedUncancelled != nil
        } tracking: {
            _ = endWork.finishedUncancelled
        }

        #expect(endWork.finishedUncancelled == true)
        settling.note(.spacingWaveEnded(cause: nil, outcome: .noOp))
    }

    /// #473: Restore and Rebuild refuse in the lane while end work runs, though isSettling reads false then.
    @Test("A settle's end work counts as settling or ending while it runs, and other end work until that ends too")
    func endWorkCountsWhileItRuns() async {
        let endWork = SettleEndWorkProbe()
        let settling = makeSettling(endWork: endWork)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))

        settling.note(.thawLaunched)
        while !endWork.started, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(endWork.started)
        #expect(!settling.isSettling && settling.isSettlingOrEnding, "the settle ended and its end work runs")

        let other = settling.beginEndWork()
        endWork.release()
        while settling.endWorkInFlight.count > 1, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(settling.endWorkInFlight == [other] && settling.isSettlingOrEnding, "the first ended; the other still runs")
        settling.endEndWork(other)
        #expect(!settling.isSettlingOrEnding)
    }

    /// #473: end work awaits the profile apply it starts, and that apply waits with settled(), so settled() returning while
    /// end work runs is what keeps it from waiting for itself. Bounded: a broken rule fails here, then the release frees it.
    @Test("settled() returns while a settle's end work runs")
    func settledReturnsWhileEndWorkRuns() async throws {
        let endWork = SettleEndWorkProbe()
        let settling = makeSettling(endWork: endWork)
        defer { endWork.release() }
        settling.note(.thawLaunched)
        #expect(try await eventually { endWork.started })
        let returned = LayoutBackupsPreimageTests.Finished()
        Task {
            await settling.settled()
            returned.finish(nil)
        }
        #expect(try await eventually { returned.done }, "settled() returns while end work runs")
    }
}

/// Settle end work that waits partway through, the way the real one waits on a profile re-apply.
@MainActor
@Observable
final class SettleEndWorkProbe {
    var started = false
    var finishedUncancelled: Bool?
    @ObservationIgnored private var gate: CheckedContinuation<Void, Never>?

    /// Only the first run waits: a replacement settle that ends during a test must not wait on a gate
    /// nobody releases.
    func run() async {
        guard !started else { return }
        started = true
        await withCheckedContinuation { gate = $0 }
        finishedUncancelled = !Task.isCancelled
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}
