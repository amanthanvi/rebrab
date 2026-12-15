//
//  NotchBannerDurationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Testing

@Suite("Banner lengths")
struct NotchBannerDurationTests {
    @Test("Only a listed length is read back; anything else is the module's default")
    func valid() {
        #expect(NotchBannerDuration.valid(NSNumber(value: 20), fallback: 10) == 20)
        #expect(NotchBannerDuration.valid(5, fallback: 10) == 5, "an integer as stored")
        for stored: Any? in [nil, 3600, 0, -3, 7, 2, Double.nan, "20"] {
            #expect(NotchBannerDuration.valid(stored, fallback: 10) == 10)
        }
        #expect(NotchBannerDuration.choices == NotchBannerDuration.choices.sorted())
        #expect(NotchBannerDuration.label(20) == "20 seconds")
    }

    @Test("1 s is a HUD's choice only, labelled in the singular; a HUD offers nothing over 5 s (S10)")
    func hudChoices() {
        #expect(NotchBannerDuration.choices == [3, 5, 10, 20, 30, 60], "A banner never offers 1 s")
        #expect(NotchBannerDuration.valid(1, fallback: 10) == 10, "1 s isn't a banner length")
        #expect(NotchBannerDuration.hudChoices == [1, 3, 5])
        #expect(NotchBannerDuration.hudChoices.allSatisfy { $0 <= NotchBannerDuration.longestHUD })
        #expect(NotchBannerDuration.valid(1, fallback: 5, among: NotchBannerDuration.hudChoices) == 1)
        #expect(NotchBannerDuration.valid(5, fallback: 1, among: NotchBannerDuration.hudChoices) == 5)
        #expect(NotchBannerDuration.valid(10, fallback: 1, among: NotchBannerDuration.hudChoices) == 1, "Longer than a HUD may show")
        #expect(NotchBannerDuration.label(1) == "1 second")
    }

    @Test("An agent banner offers 15 s to 10 minutes; nothing else is read back (S9)")
    func agentChoices() {
        #expect(NotchBannerDuration.agentChoices == [15, 30, 60, 120, 300, 600])
        #expect(NotchBannerDuration.agentChoices == NotchBannerDuration.agentChoices.sorted())
        #expect(NotchBannerDuration.valid(15, fallback: 30, among: NotchBannerDuration.agentChoices) == 15, "The shortest")
        #expect(NotchBannerDuration.valid(600, fallback: 30, among: NotchBannerDuration.agentChoices) == 600, "The longest")
        for stored: Any? in [nil, 10, 14, 601, 3600, 0, -15, Double.nan, "600"] {
            #expect(NotchBannerDuration.valid(stored, fallback: 30, among: NotchBannerDuration.agentChoices) == 30)
        }
        #expect(NotchBannerDuration.valid(600, fallback: 10) == 10, "An ordinary banner never shows for 10 minutes")
    }

    @Test("Whole minutes read as minutes, from 1 minute up; everything else as seconds")
    func minuteLabels() {
        #expect(NotchBannerDuration.label(15) == "15 seconds")
        #expect(NotchBannerDuration.label(30) == "30 seconds")
        #expect(NotchBannerDuration.label(60) == "1 minute")
        #expect(NotchBannerDuration.label(120) == "2 minutes")
        #expect(NotchBannerDuration.label(300) == "5 minutes")
        #expect(NotchBannerDuration.label(600) == "10 minutes")
        #expect(NotchBannerDuration.label(90) == "90 seconds", "Not a whole minute")
        #expect(NotchBannerDuration.choices.map(NotchBannerDuration.label).last == "1 minute", "Every module's longest banner choice")
    }
}
