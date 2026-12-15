//
//  AdapterExitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
@testable import NotchNowPlaying
import Testing

/// How the reaper reports an exit from what `waitpid` gave it.
struct AdapterExitTests {
    @Test func aReapedStatusIsDecoded() {
        #expect(SpawnedAdapterChild.exit(reaped: true, status: 0) == .exited(0))
        #expect(SpawnedAdapterChild.exit(reaped: true, status: 3 << 8) == .exited(3))
        #expect(SpawnedAdapterChild.exit(reaped: true, status: SIGKILL) == .signaled(SIGKILL))
    }

    @Test func aChildReapedElsewhereIsUnknownNotExitZero() {
        // waitid or waitpid failed (ECHILD): the status variable was never written.
        #expect(SpawnedAdapterChild.exit(reaped: false, status: 0) == .unknown)
        #expect(AdapterExit.unknown.description == "unknown status")
    }
}
