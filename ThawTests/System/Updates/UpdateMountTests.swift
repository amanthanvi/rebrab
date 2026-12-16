//
//  UpdateMountTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import Thaw

@Suite("Read-only software update mounts")
struct UpdateMountTests {
    /// No command is executed. Check ownership, flags and cleanup against an empty private folder.
    @Test("A successful inspection and an invalid app both detach and remove their own mountpoint", arguments: [true, false])
    func inspection(valid: Bool) async throws {
        let disk = FileManager.default.temporaryDirectory.appending(path: "fixture.dmg")
        let calls = Mutex<[[String]]>([])
        let mount = UpdateMount { arguments in calls.withLock { $0.append(arguments) } }
        do {
            try await mount.inspect(disk) { folder in
                #expect(FileManager.default.fileExists(atPath: folder.path))
                if !valid { throw UpdateFailure.verification }
            }
            #expect(valid)
        } catch {
            #expect(!valid)
            #expect(error as? UpdateFailure == .verification)
        }
        let commands = calls.withLock { $0 }
        try #require(commands.count == 2)
        let folder = try #require(commands[1].last)
        #expect(commands[0] == ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", folder, disk.path])
        #expect(commands[1] == ["detach", folder])
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    @Test("Cancelling the user request waits through detach and then reports cancellation")
    func cancellation() async throws {
        let disk = FileManager.default.temporaryDirectory.appending(path: "fixture.dmg")
        let began = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let detached = Mutex(false)
        let mount = UpdateMount { arguments in
            if arguments.first == "detach" {
                try Task.checkCancellation()
                detached.withLock { $0 = true }
            }
        }
        let task = Task {
            try await mount.inspect(disk) { _ in
                began.continuation.finish()
                for await _ in release.stream {}
            }
        }
        for await _ in began.stream {}
        task.cancel()
        release.continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(detached.withLock { $0 })
    }

    @Test("Cancellation during attachment skips verification and still owns the mount through detach")
    func cancelledAttachment() async {
        let disk = FileManager.default.temporaryDirectory.appending(path: "fixture.dmg")
        let attaching = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let detached = Mutex(false)
        let mount = UpdateMount { arguments in
            if arguments.first == "attach" {
                attaching.continuation.finish()
                for await _ in resume.stream {}
                try Task.checkCancellation()
            } else {
                try Task.checkCancellation()
                detached.withLock { $0 = true }
            }
        }
        let task = Task {
            try await mount.inspect(disk) { _ in Issue.record("Verified a cancelled download") }
        }
        for await _ in attaching.stream {}
        task.cancel()
        resume.continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(detached.withLock { $0 })
    }

    @Test("Refusing an attachment never inspects the directory, and a failed detach cannot yield a download")
    func failure() async throws {
        let disk = FileManager.default.temporaryDirectory.appending(path: "fixture.dmg")
        let rejected = UpdateMount { _ in throw UpdateFailure.verification }
        await #expect(throws: UpdateFailure.verification) {
            try await rejected.inspect(disk) { _ in Issue.record("Inspected an unattached disk") }
        }
        let busy = UpdateMount { arguments in
            if arguments.first == "detach" { throw CocoaError(.fileWriteUnknown) }
        }
        await #expect(throws: UpdateFailure.detach) { try await busy.inspect(disk) { _ in } }
    }
}
