//
//  SettingsLinkReaderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The pipe reader's coalescing buffer: what it admits, what it keeps at overflow, and the order the consumer takes it in (#428).
@Suite("Settings link reader", .serialized, .scratchDefaults)
@MainActor
struct SettingsLinkReaderTests {
    private typealias State = SettingsLinkEndpoint.ReaderState

    // MARK: Admission, without an endpoint

    @Test("A read after close is dropped before the cap, the latch or the terminal is looked at")
    func closedDropsFirst() {
        var state = State()
        state.closed = true
        state.overflowed = true
        do {
            let admission = admit(&state, Data(repeating: 1, count: 4), cap: 1)
            #expect(admission == .dropped)
        }
        #expect(state.pending.isEmpty)
        #expect(state.terminal == .none)
        #expect(!state.disconnectInputOnCancel)
    }

    @Test("Overflow keeps what was buffered, appends nothing, ends the stream and asks for the input to close")
    func overflowKeepsBufferedBytes() {
        var state = State()
        do {
            let admission = admit(&state, Data(repeating: 1, count: 6), cap: 8)
            #expect(admission == .admitted)
        }
        do {
            let admission = admit(&state, Data(repeating: 1, count: 2), cap: 8)
            #expect(admission == .admitted, "exactly the cap fits")
        }
        do {
            let admission = admit(&state, Data(repeating: 2, count: 1), cap: 8)
            #expect(admission == .overflow)
        }
        #expect(state.pending == Data(repeating: 1, count: 8))
        #expect(state.terminal == .overflow)
        #expect(state.overflowed)
        #expect(state.disconnectInputOnCancel)
    }

    @Test("The overflow latch survives the consumer's take, so a later read that would fit still overflows")
    func overflowLatchIsSticky() {
        var state = State()
        _ = admit(&state, Data(repeating: 1, count: 9), cap: 8)
        let taken = state.take()
        #expect(taken.batch.isEmpty)
        #expect(taken.terminal == .overflow)
        #expect(state.pending.isEmpty && state.terminal == .none)
        #expect(state.overflowed)
        do {
            let admission = admit(&state, Data([1]), cap: 8)
            #expect(admission == .overflow)
        }
        #expect(state.pending.isEmpty)
    }

    @Test("A take hands over the whole buffer and the terminal, and leaves both empty")
    func takeTakesEverything() {
        var state = State()
        do {
            let admission = admit(&state, Data([1, 2]), cap: 8)
            #expect(admission == .admitted)
        }
        do {
            let admission = admit(&state, Data([3]), cap: 8)
            #expect(admission == .admitted)
        }
        let eofAdmitted = admitEOF(&state)
        #expect(eofAdmitted)
        let taken = state.take()
        #expect(taken.batch == Data([1, 2, 3]))
        #expect(taken.terminal == .eof)
        #expect(state.pending.isEmpty && state.terminal == .none)
    }

    @Test("End of file is recorded unless the reader was closed or had overflowed")
    func eofIsRecordedOnlyWhenLive() {
        var live = State()
        let liveAdmitted = admitEOF(&live)
        #expect(liveAdmitted && live.terminal == .eof)
        var closed = State()
        closed.closed = true
        let closedAdmitted = admitEOF(&closed)
        #expect(!closedAdmitted && closed.terminal == .none)
        var overflowed = State()
        _ = admit(&overflowed, Data([1, 2]), cap: 1)
        let overflowedAdmitted = admitEOF(&overflowed)
        #expect(!overflowedAdmitted && overflowed.terminal == .overflow)
    }

    @Test("A 40 MiB frame in 128-byte reads coalesces into one buffer and decodes whole")
    func largeFrameInTinyReads() throws {
        let message = SettingsLinkMessage.status(topic: "t", payload: Data(repeating: 0x61, count: 30 * 1024 * 1024))
        let line = message.line
        #expect(line.count > 40 * 1024 * 1024 - 64 && line.count <= SettingsLinkMessage.maximumLineBytes)
        var state = State()
        var offset = 0
        while offset < line.count {
            let end = min(offset + 128, line.count)
            do {
                let admission = admit(&state, line[offset ..< end], cap: SettingsLinkEndpoint.maximumQueuedInputBytes)
                #expect(admission == .admitted)
            }
            offset = end
        }
        let taken = state.take()
        #expect(taken.batch.count == line.count)
        let body = taken.batch.dropLast()
        #expect(SettingsLinkMessage(line: Data(body)) == message)
    }

    // MARK: The read size

    @Test("The read size bounds a read whether or not the pipe reports how much is waiting")
    func maximumReadBytesBoundsBothReads() throws {
        let pipe = Pipe()
        defer {
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        // A read that found the pipe empty would block on it for good, so the read end doesn't block: it answers
        // `.wouldBlock`, which the guard below records. The preload is more than the 4,096 bytes a read of
        // unreported size takes, so a read that ignores the limit finds data and fails the count instead.
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        try pipe.fileHandleForWriting.write(contentsOf: Data(repeating: 7, count: 8192))
        for estimated: UInt in [0, 1000] {
            guard case let .data(data) = SettingsLinkEndpoint.readPipeChunk(fd: fd, estimated: estimated, maximumReadBytes: 16) else {
                Issue.record("a read of a pipe holding bytes must return data (estimated \(estimated))")
                return
            }
            #expect(data.count == 16, "estimated \(estimated)")
        }
    }

    // MARK: A real pipe

    @Test("A frame read 16 bytes at a time reaches the consumer once, in one take, past 300,000 reads")
    func shortReadsOfALegalFrame() async throws {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        let message = SettingsLinkMessage.status(topic: "t", payload: Data(repeating: 0x62, count: 3_900_000))
        let frame = message.line
        #expect(frame.count / 16 > 262_144, "more reads than a queue bounded at 262,144 events could hold")
        var received = [SettingsLinkMessage]()
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            maximumReadBytes: 16,
            onMessage: { received.append($0) }
        )
        defer { endpoint.close(disconnectPipes: true) }

        // The writer blocks whenever the pipe is full, so it runs off the main actor. The consumer, which needs
        // the main actor, is held back by blocking it here until every byte is buffered.
        // A write to a reader that has let go fails with EPIPE, which the writer ignores, instead of raising SIGPIPE.
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        Task.detached { try? writer.write(contentsOf: frame) }
        // Every byte buffered proves every byte was written, so nothing joins the writer: a reader that stopped
        // reading fails here and the deferred closes end the writer.
        try await spinMainActor { endpoint.queuedInputByteCount >= frame.count || endpoint.didOverflow }
        try #require(endpoint.queuedInputByteCount == frame.count)
        #expect(!endpoint.didOverflow)
        #expect(received.isEmpty)

        #expect(await settingsLinkWait { received.count == 1 })
        #expect(received == [message])
        #expect(endpoint.queuedInputByteCount == 0)
        #expect(endpoint.isOpen)
    }

    @Test("The read size sets how far the buffer fills before a write overflows it")
    func readSizeDecidesWhatOverflowKeeps() async throws {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            maximumQueuedInputBytes: 100,
            maximumReadBytes: 16,
            onMessage: { _ in }
        )
        defer { endpoint.close(disconnectPipes: true) }

        // 112 bytes are read 16 at a time: six reads fit under 100, the seventh doesn't. One read of them all would keep nothing.
        try input.fileHandleForWriting.write(contentsOf: Data(repeating: 0x78, count: 112))
        try await spinMainActor { endpoint.didOverflow }
        #expect(endpoint.queuedInputByteCount == 96)
    }

    @Test(
        "Overflow lets go of the input while the consumer is held, then delivers what was buffered and closes once",
        arguments: [false, true]
    )
    func overflowDeliversBufferedThenClosesOnce(disconnectsPipesOnForcedClose: Bool) async throws {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        var received = [SettingsLinkMessage]()
        var closes = 0
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            maximumQueuedInputBytes: 256,
            disconnectsPipesOnForcedClose: disconnectsPipesOnForcedClose,
            onMessage: { received.append($0) },
            onClose: { closes += 1 }
        )
        defer { endpoint.close(disconnectPipes: true) }

        var frames = Data()
        for _ in 0 ..< 3 {
            frames.append(SettingsLinkMessage.settingsChanged.line)
        }
        try input.fileHandleForWriting.write(contentsOf: frames)
        try await spinMainActor { endpoint.queuedInputByteCount == frames.count }
        try input.fileHandleForWriting.write(contentsOf: Data(repeating: 0x78, count: 300))
        // The main actor stays held through every check below, so the consumer can't be what closes the input.
        try await spinMainActor { endpoint.didOverflow && endpoint.hasQueuedTerminal }
        try await spinMainActor { endpoint.isInputClosed }
        let writeFD = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        let probe: [UInt8] = [0x0A]
        let wrote = probe.withUnsafeBytes { Darwin.write(writeFD, $0.baseAddress, 1) }
        let writeError = errno
        #expect(wrote == -1 && writeError == EPIPE, "the reader closed its input itself (wrote \(wrote), errno \(writeError))")
        #expect(received.isEmpty && closes == 0)
        #expect(endpoint.queuedInputByteCount == frames.count)

        #expect(await settingsLinkWait { closes == 1 })
        #expect(received == [.settingsChanged, .settingsChanged, .settingsChanged])
        #expect(!endpoint.isOpen)
        #expect(endpoint.queuedInputByteCount == 0)
        #expect(closes == 1)
    }

    @Test("A close empties the buffer and the queued end of file, and nothing is delivered after it")
    func closeEmptiesTheBuffer() async throws {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        var received = [SettingsLinkMessage]()
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            onMessage: { received.append($0) }
        )
        defer { endpoint.close(disconnectPipes: true) }
        try input.fileHandleForWriting.write(contentsOf: SettingsLinkMessage.settingsChanged.line)
        try input.fileHandleForWriting.close()
        try await spinMainActor { endpoint.queuedInputByteCount > 0 && endpoint.hasQueuedTerminal }
        endpoint.close()
        #expect(endpoint.queuedInputByteCount == 0)
        #expect(!endpoint.hasQueuedTerminal)
        #expect(endpoint.isReaderClosed, "a read that lands after the close is dropped")
        await mainActorQueueDrained()
        #expect(received.isEmpty)
    }

    // MARK: The consumer's order

    /// Which check closes the endpoint (`checks` is how many deadline checks pass first) and which terminal waits behind it.
    nonisolated struct DeadlineArm: Sendable, CustomTestStringConvertible {
        let checks: Int
        let overflow: Bool
        var testDescription: String { "\(checks) checks pass, then \(overflow ? "an overflow" : "an end of file")" }
    }

    nonisolated static let deadlineArms = [
        // The second frame's own check, inside the batch, closes: nothing after it runs.
        DeadlineArm(checks: 2, overflow: false), DeadlineArm(checks: 2, overflow: true),
        // Both frames go through, and the check after the batch closes: the terminal still isn't reported.
        DeadlineArm(checks: 3, overflow: false), DeadlineArm(checks: 3, overflow: true),
    ]

    @Test("A deadline that closes the endpoint around a batch leaves the terminal behind it unreported", arguments: deadlineArms)
    func deadlineAroundBatchSuppressesTerminal(arm: DeadlineArm) async throws {
        let input = Pipe()
        let output = Pipe()
        defer { try? output.fileHandleForReading.close() }
        var frames = Data()
        frames.append(SettingsLinkMessage.settingsChanged.line)
        frames.append(SettingsLinkMessage.quit.line)
        let start = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        var checksBeforeExpiry: Int?
        var received = [SettingsLinkMessage]()
        var closes = 0
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            // Room for the two frames and no more, so the next write is what overflows.
            maximumQueuedInputBytes: arm.overflow ? frames.count + 4 : SettingsLinkEndpoint.maximumQueuedInputBytes,
            now: {
                guard let remaining = checksBeforeExpiry else { return start }
                checksBeforeExpiry = remaining - 1
                return remaining > 0 ? start : start + .seconds(2)
            },
            sleepUntil: { try await sleeper.sleep(until: $0) },
            onMessage: { received.append($0) },
            onClose: { closes += 1 }
        )
        let drain = Task { @MainActor in await endpoint.drainInput(timeout: .seconds(1)) }
        defer {
            endpoint.close()
            drain.cancel()
            try? input.fileHandleForWriting.close()
        }
        try #require(await settingsLinkWait { !sleeper.targets.isEmpty })

        // Two frames and a terminal, taken together, with the consumer held back until all of it is buffered.
        checksBeforeExpiry = arm.checks
        try input.fileHandleForWriting.write(contentsOf: frames)
        // Apart from the frames, so one read can't take both: the frames are buffered before the overflow arrives.
        try await spinMainActor { endpoint.queuedInputByteCount == frames.count }
        if arm.overflow {
            try input.fileHandleForWriting.write(contentsOf: Data(repeating: 0x78, count: 16))
        } else {
            try input.fileHandleForWriting.close()
        }
        try await spinMainActor { endpoint.queuedInputByteCount == frames.count && endpoint.hasQueuedTerminal }

        #expect(await settingsLinkWait(timeout: .seconds(5)) { !endpoint.isOpen })
        #expect(received == (arm.checks == 2 ? [.settingsChanged] : [.settingsChanged, .quit]))
        #expect(closes == 0, "a closed endpoint reports no end of file or overflow")
    }

    @Test("An end of file with nothing buffered closes without reading the clock, even past the deadline")
    func terminalOnlyWakeReadsNoClock() async throws {
        let input = Pipe()
        let output = Pipe()
        defer { try? output.fileHandleForReading.close() }
        let clock = TestClock()
        let sleeper = ControlledDrainSleeper()
        var reads = 0
        var closes = 0
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            now: {
                reads += 1
                return clock.now
            },
            sleepUntil: { try await sleeper.sleep(until: $0) },
            onMessage: { _ in },
            onClose: { closes += 1 }
        )
        let drain = Task { @MainActor in await endpoint.drainInput(timeout: .seconds(1)) }
        defer {
            endpoint.close()
            drain.cancel()
        }
        try #require(await settingsLinkWait { !sleeper.targets.isEmpty })
        let readsBefore = reads
        clock.now += .seconds(2)
        try input.fileHandleForWriting.close()

        #expect(await settingsLinkWait(timeout: .seconds(5)) { closes == 1 })
        #expect(reads == readsBefore, "a wake with nothing but a terminal checks no deadline")
        #expect(!endpoint.isOpen)
    }

    // MARK: Helpers

    // A mutating call can't sit inside #expect's closure.
    private func admit(_ state: inout State, _ data: Data, cap: Int) -> SettingsLinkEndpoint.Admission {
        state.admit(data, cap: cap)
    }

    private func admitEOF(_ state: inout State) -> Bool {
        state.admitEOF()
    }

    /// Blocks the main actor, so the consumer can't run, until the condition holds or two minutes pass.
    private func spinMainActor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(120)
        while !condition(), ContinuousClock.now < deadline {
            Darwin.usleep(1_000)
        }
        try #require(condition())
    }
}
