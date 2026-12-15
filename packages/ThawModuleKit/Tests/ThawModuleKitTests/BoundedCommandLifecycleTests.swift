//
//  BoundedCommandLifecycleTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@_spi(Testing) import ThawModuleKit

@Suite("Bounded command launch lifecycle", .serialized)
struct BoundedCommandLifecycleTests {
    @Test("Cancel during spawn never runs the child")
    func cancellationBeforeRegistration() async throws {
        try await withPausedSpawn { launch, marker in
            // The real child is already spawned. A runnable child would write while registration is held.
            try await Task.sleep(for: .milliseconds(300))
            launch.task.cancel()
            launch.release.signal()
            #expect(await launch.task.value == nil)
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    @Test("Shutdown waits for an in-flight spawn and prevents its child from running")
    func shutdownBeforeRegistration() async throws {
        try await withPausedSpawn { launch, marker in
            let finished = Mutex(false)
            let stopping = Task.detached {
                BoundedCommand.terminateAll()
                finished.withLock { $0 = true }
            }
            let deadline = ContinuousClock.now + .seconds(2)
            while !BoundedCommand.isStopping, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(BoundedCommand.isStopping)
            try await Task.sleep(for: .milliseconds(50))
            let returnedEarly = finished.withLock { $0 }
            #expect(!returnedEarly)

            launch.release.signal()
            await stopping.value
            #expect(await launch.task.value == nil)
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    private struct Launch {
        let task: Task<String?, Never>
        let release: DispatchSemaphore
    }

    private func withPausedSpawn(_ body: (Launch, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let marker = directory.appending(path: "started")
        let (entries, entered) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let task = Task {
            let result = await BoundedCommand.run(
                ["/bin/sh", "-c", "echo started > \"$1\"", "fixture", marker.path],
                timeout: 5,
                afterSpawn: {
                    entered.yield(())
                    _ = release.wait(timeout: .now() + .seconds(5))
                }
            )
            entered.finish()
            return result
        }
        do {
            var stream = entries.makeAsyncIterator()
            try #require(await stream.next() != nil)
            try await body(Launch(task: task, release: release), marker)
        } catch {
            task.cancel()
            release.signal()
            _ = await task.value
            BoundedCommand.resumeForTesting()
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        BoundedCommand.resumeForTesting()
        try? FileManager.default.removeItem(at: directory)
    }
}
