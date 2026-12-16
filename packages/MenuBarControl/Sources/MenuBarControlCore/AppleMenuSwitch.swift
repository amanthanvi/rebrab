//
//  AppleMenuSwitch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The individual visibility switches that System Settings exposes beside the app list.
/// Their raw values are journal keys. No bundle ID or layout string is a preference key.
public enum AppleMenuSwitch: String, CaseIterable, Codable, Sendable {
    case siri = "showSiri"
    case spotlight = "showSpotlight"
    case timeMachine = "showTimeMachine"
    case weather = "showWeather"
    case vpn = "showVPN"
    case textInput = "visible"
}

/// Apple switches only go from on (or the system default) to off and back.
/// The original survives both the hide and its restore until read-back proves restoration.
public struct AppleSwitchEntry: Equatable, Codable, Sendable {
    public let original: Bool?
    public var confirmed: Bool
    /// Missing on Per-app entries, including ones saved before Standard used switches.
    /// A normal quit may restore only the switches borrowed by Standard.
    public var standard: Bool?
    public let at: Date
}

public extension Journal {
    var appleHides: [AppleMenuSwitch: AppleSwitchEntry] { appleSwitches ?? [:] }

    /// Save before switching an item off. A repeated attempt never adopts our write as the original.
    mutating func recordAppleHide(_ item: AppleMenuSwitch, original: Bool?, standard: Bool = false, at: Date = Date()) {
        guard original != false, appleSwitches?[item] == nil else { return }
        if appleSwitches == nil { appleSwitches = [:] }
        appleSwitches?[item] = AppleSwitchEntry(original: original, confirmed: false, standard: standard ? true : nil, at: at)
    }

    mutating func confirmAppleHide(_ item: AppleMenuSwitch, standard: Bool = false) {
        appleSwitches?[item]?.confirmed = true
        appleSwitches?[item]?.standard = standard ? true : nil
    }

    mutating func removeAppleHide(_ item: AppleMenuSwitch) {
        appleSwitches?[item] = nil
        if appleSwitches?.isEmpty == true { appleSwitches = nil }
    }
}
