//
//  HandoffFileTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Synchronization
import Testing
@testable import Thaw

/// #428 PR 3a: the import file in a handoff directory. The child's `withHandoffFile` writes it and removes only its own file;
/// the host's `readHandoffFile` takes only a regular, private, single-link file within the cap, still the one it opened, and
/// refuses without unlinking anything else. Every wait is bounded.
@MainActor
@Suite("Settings link handoff file", .serialized, .windowsOffDesktop)
struct HandoffFileTests {
    private let scratch: HandoffScratch
    private let directory: HandoffDirectory
    private let id = UUID()

    init() throws {
        scratch = try HandoffScratch()
        directory = try HandoffDirectory.create(root: scratch.root)
    }

    private var file: URL {
        scratch.leaf(directory.leafName).appendingPathComponent(HandoffDirectory.fileName(id))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    // MARK: The child's write

    @Test("The file holds the whole write while the request runs, a short or interrupted write included, and is gone after")
    func writesTheWholeFileForTheRequest() async throws {
        let data = Data((0 ..< 5000).map { UInt8($0 % 251) })
        var calls = 0, closes = 0
        let read = try await directory.withHandoffFile(id, writing: data, write: { descriptor, bytes, count in
            calls += 1
            if calls.isMultiple(of: 3) {
                errno = EINTR
                return -1
            }
            return Darwin.write(descriptor, bytes, min(count, 7))
        }, close: { closes += 1; return Darwin.close($0) }, during: {
            #expect(scratch.exists(file))
            return try directory.readHandoffFile(id)
        })
        #expect(read == data && closes == 1)
        #expect(!scratch.exists(file))
    }

    @Test("A name replaced during the request stays; a request that throws or is cancelled leaves no file")
    func removesOnlyItsOwnFile() async throws {
        try await directory.withHandoffFile(id, writing: Data("{}".utf8)) {
            rename(file.path, file.path + ".moved")
            scratch.file(file, "replacement")
        }
        #expect(scratch.contents(file) == "replacement", "the replacement stays")
        unlink(file.path)

        struct Refused: Error {}
        await #expect(throws: Refused.self) {
            try await directory.withHandoffFile(id, writing: Data("{}".utf8)) { throw Refused() }
        }
        #expect(!scratch.exists(file))

        let finished = Mutex(false)
        let task = Task { @MainActor [directory, id] in
            _ = try? await directory.withHandoffFile(id, writing: Data("{}".utf8)) { try await Task.sleep(for: .seconds(30)) }
            finished.withLock { $0 = true }
        }
        #expect(await eventually { scratch.exists(file) })
        task.cancel()
        #expect(await eventually { finished.withLock { $0 } })
        #expect(!scratch.exists(file), "cancelled: gone")
    }

    @Test("A write that runs out of space or a close that fails fails the handoff before the request, and leaves no file")
    func failedWriteOrCloseRunsNoRequest() async throws {
        var ran = false, closes = 0
        await #expect(throws: HandoffDirectory.Failure.io(ENOSPC)) {
            try await directory.withHandoffFile(id, writing: Data("{}".utf8), write: { descriptor, bytes, _ in
                _ = Darwin.write(descriptor, bytes, 1)
                errno = ENOSPC
                return -1
            }, close: { closes += 1; return Darwin.close($0) }, during: { ran = true })
        }
        #expect(!ran && !scratch.exists(file), "the partial file is gone")
        #expect(closes == 1, "the descriptor is closed once")

        closes = 0
        await #expect(throws: HandoffDirectory.Failure.io(EIO)) {
            try await directory.withHandoffFile(id, writing: Data("{}".utf8), close: { descriptor in
                closes += 1
                Darwin.close(descriptor)
                errno = EIO
                return -1
            }, during: { ran = true })
        }
        #expect(!ran && !scratch.exists(file))
        #expect(closes == 1, "a failed close isn't tried again")
    }

    @Test("A name that already exists isn't written over or removed")
    func existingNameIsLeftAlone() async throws {
        scratch.file(file, "theirs")
        await #expect(throws: HandoffDirectory.Failure.io(EEXIST)) {
            try await directory.withHandoffFile(id, writing: Data("ours".utf8)) {}
        }
        #expect(scratch.contents(file) == "theirs")
    }

    // MARK: The host's read

    @Test("A file is read once: the read unlinks it, and a second read finds nothing")
    func readsOnce() throws {
        scratch.file(file, "{\"a\":1}")
        #expect(try directory.readHandoffFile(id) == Data("{\"a\":1}".utf8))
        #expect(!scratch.exists(file))
        #expect(throws: HandoffDirectory.Failure.missing) { try directory.readHandoffFile(id) }
    }

    @Test("A FIFO is refused at once and left")
    func fifoIsRefusedWithoutBlocking() async throws {
        mkfifo(file.path, 0o600)
        nonisolated(unsafe) let reader = directory
        let result = Mutex<Result<Data, HandoffDirectory.Failure>?>(nil)
        Thread.detachNewThread { [id] in
            do throws(HandoffDirectory.Failure) {
                let data = try reader.readHandoffFile(id)
                result.withLock { $0 = .success(data) }
            } catch {
                result.withLock { $0 = .failure(error) }
            }
        }
        let returned = await eventually { result.withLock { $0 != nil } }
        #expect(returned, "the open didn't block")
        if !returned {
            // Free the blocked open by opening the other end, so the test ends.
            let writer = Darwin.open(file.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { Darwin.close(writer) }
            _ = await eventually { result.withLock { $0 != nil } }
        }
        #expect(isRefused(result.withLock { $0 }))
        #expect(scratch.exists(file))
    }

    @Test("A symlink, a second link, group or other access, and a file over the cap are refused and left")
    func unsafeFilesAreRefusedAndLeft() throws {
        let target = scratch.file(scratch.root.appendingPathComponent("target"), String(repeating: "x", count: 17))
        symlink(target.path, file.path)
        #expect(throws: HandoffDirectory.Failure.refused, "refused at the open, not followed to a file over the cap") {
            try directory.readHandoffFile(id, maxBytes: 16)
        }
        #expect(scratch.exists(file))
        unlink(file.path)

        scratch.file(file)
        link(file.path, file.path + ".second")
        #expect(throws: HandoffDirectory.Failure.refused) { try directory.readHandoffFile(id) }
        #expect(scratch.exists(file))
        unlink(file.path + ".second")

        chmod(file.path, 0o644)
        #expect(throws: HandoffDirectory.Failure.refused) { try directory.readHandoffFile(id) }
        #expect(scratch.exists(file))
        chmod(file.path, 0o600)

        scratch.file(file, String(repeating: "x", count: 17))
        #expect(throws: HandoffDirectory.Failure.tooLarge) { try directory.readHandoffFile(id, maxBytes: 16) }
        #expect(scratch.exists(file), "refused before it's unlinked")
    }

    @Test("A file that grows past the cap after its size is checked is refused")
    func grownFileIsTooLarge() throws {
        scratch.file(file, String(repeating: "x", count: 10))
        #expect(throws: HandoffDirectory.Failure.tooLarge) {
            try directory.readHandoffFile(id, maxBytes: 16, betweenOpenAndCompare: {
                let grower = Darwin.open(file.path, O_WRONLY | O_APPEND)
                _ = Darwin.write(grower, "0123456789", 10)
                Darwin.close(grower)
            })
        }
    }

    @Test("A file replaced after it was opened is refused and the replacement stays")
    func replacedFileIsRefusedAndLeft() throws {
        scratch.file(file, "original")
        #expect(throws: HandoffDirectory.Failure.refused) {
            try directory.readHandoffFile(id, betweenOpenAndCompare: {
                rename(file.path, file.path + ".moved")
                scratch.file(file, "replacement")
            })
        }
        #expect(scratch.contents(file) == "replacement")
    }

    @Test("A file that can't be unlinked isn't read")
    func unlinkMustSucceedBeforeTheRead() throws {
        scratch.file(file)
        let leaf = scratch.leaf(directory.leafName)
        chmod(leaf.path, 0o500)
        defer { chmod(leaf.path, 0o700) }
        #expect(throws: HandoffDirectory.Failure.refused) { try directory.readHandoffFile(id) }
        #expect(scratch.exists(file))
    }

    private func isRefused(_ result: Result<Data, HandoffDirectory.Failure>?) -> Bool {
        if case .failure(.refused) = result { return true }
        return false
    }
}
