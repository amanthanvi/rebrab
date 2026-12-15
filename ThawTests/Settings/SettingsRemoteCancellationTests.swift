//
//  SettingsRemoteCancellationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Settings request cancellation")
struct SettingsRemoteCancellationTests {
    enum Reply: CaseIterable, Sendable {
        case immediateSuccess, immediateFailure, lateSuccess
    }

    @Test("A cancelled Settings request rejects both immediate and late replies", arguments: Reply.allCases)
    func cancellingRequestRetiresItsWaiter(reply: Reply) async throws {
        var id: UUID?
        let remote = SettingsRemote { message in
            if case let .request(requestID, _, _) = message { id = requestID }
        }
        var retired = false
        let request = Task { @MainActor in
            do {
                let _: Bool = try await remote.request("test.unanswered", true, patience: .seconds(30))
            } catch is CancellationError {
                retired = true
            } catch {
                Issue.record("Unexpected request error: \(error)")
            }
        }
        defer { request.cancel() }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { id != nil })
        let requestID = try #require(id)
        request.cancel()
        if reply == .lateSuccess {
            #expect(await settingsLinkWait(timeout: .seconds(3)) { retired })
        }
        if reply == .immediateFailure {
            remote.answered(id: requestID, payload: nil, failure: "fixture host refusal")
        } else {
            remote.answered(id: requestID, payload: SettingsLinkPayload.encode(true), failure: nil)
        }
        await request.value
        #expect(retired)
    }
}
