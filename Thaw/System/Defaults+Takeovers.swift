//
//  Defaults+Takeovers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// What Rebrab takes over or watches for: stand-ins for Apple's menu extras, the recording watch,
/// native app hiding and the other opt-in behaviours.
nonisolated extension Defaults.DefaultValue {
    static let autoZenWhileSharingScreen = false
    static let zenKeepsControls = false
    static let zenClearsPerApp = false
    static let zenHidesControlIcon = false
    static let fetchReleaseNotes = true
    static let showReleaseNotesAfterUpdate = true
    static let showSpaceIndicator = false
    static let enableRecordingWatch = false
    static let enableNativeAppHiding = false
    static let enablePerAppAppleItems = false
    static let enableStandardAppleItems = false
    /// Stand-ins for Apple menu extras Thaw removes while they sit in a
    /// hidden section. Each is off by default and independent of the others.
    static let enableModuleStandIns = false
    /// The Control Center modules left as Apple's own while the others are
    /// replaced, by stand-in raw value. Empty replaces all four.
    static let skippedModuleStandIns: [String] = []
    static let enableTimeMachineTakeover = false
    static let enableTimerTakeover = false
    static let enableTextInputTakeover = false
    static let zenModeWhileRecording = false
    /// Where the recording watch's announcements appear: the storage key
    /// of a RecordingWatchScreen, parsed back on load.
    static let recordingWatchScreen = RecordingWatchScreen.screenWithPointer
    /// Where along the top of that display they appear.
    static let recordingWatchPlacement = ThawHUDPlacement.center
    static let enableDesktopMenuHiding = false
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's takeover and watch settings.
    static var takeoverRegistrations: [Key: Any] {
        [
            .autoZenWhileSharingScreen: DefaultValue.autoZenWhileSharingScreen,
            .zenKeepsControls: DefaultValue.zenKeepsControls,
            .zenClearsPerApp: DefaultValue.zenClearsPerApp,
            .zenHidesControlIcon: DefaultValue.zenHidesControlIcon,
            .fetchReleaseNotes: DefaultValue.fetchReleaseNotes,
            .showReleaseNotesAfterUpdate: DefaultValue.showReleaseNotesAfterUpdate,
            .showSpaceIndicator: DefaultValue.showSpaceIndicator,
            .enableRecordingWatch: DefaultValue.enableRecordingWatch,
            .enableNativeAppHiding: DefaultValue.enableNativeAppHiding,
            .enablePerAppAppleItems: DefaultValue.enablePerAppAppleItems,
            .enableStandardAppleItems: DefaultValue.enableStandardAppleItems,
            .enableModuleStandIns: DefaultValue.enableModuleStandIns,
            .enableTimeMachineTakeover: DefaultValue.enableTimeMachineTakeover,
            .enableTimerTakeover: DefaultValue.enableTimerTakeover,
            .enableTextInputTakeover: DefaultValue.enableTextInputTakeover,
            .zenModeWhileRecording: DefaultValue.zenModeWhileRecording,
            .recordingWatchPlacement: DefaultValue.recordingWatchPlacement.rawValue,
            .enableDesktopMenuHiding: DefaultValue.enableDesktopMenuHiding,
        ]
    }
}
