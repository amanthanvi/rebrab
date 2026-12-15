//
//  AlertActivationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Testing
@testable import WidgetsCore

@MainActor
@Suite("An alert gives the front back to the app that had it")
struct AlertActivationTests {
    @Test("The module comes forward for the alert, then the front goes back to the app it came from")
    func givesBack() {
        var steps: [String] = []
        let activation = AlertActivation(
            ownProcess: 100,
            frontmost: { 200 },
            activateSelf: { steps.append("activate self") },
            giveBack: { steps.append("give back \($0)") }
        )
        let answer = activation.around { () -> Int in
            steps.append("alert")
            return 7
        }
        #expect(answer == 7)
        #expect(steps == ["activate self", "alert", "give back 200"])
    }

    @Test("When the module was already in front, or nothing was, there is nothing to give back")
    func nothingToGiveBack() {
        for front in [100 as pid_t?, nil] {
            var steps: [String] = []
            let activation = AlertActivation(
                ownProcess: 100,
                frontmost: { front },
                activateSelf: { steps.append("activate self") },
                giveBack: { steps.append("give back \($0)") }
            )
            activation.around { steps.append("alert") }
            #expect(steps == ["activate self", "alert"])
        }
    }
}
