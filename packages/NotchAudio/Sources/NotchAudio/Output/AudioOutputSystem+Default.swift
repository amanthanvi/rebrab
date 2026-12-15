//
//  AudioOutputSystem+Default.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreAudio

public extension AudioOutputSystem {
    /// The default output's ID; a system that can't read it alone reads the whole state.
    func defaultOutput() -> AudioObjectID? {
        state().current?.id
    }

    /// The output's selected data source, or nil where the device has none.
    func dataSource(of _: AudioObjectID) -> UInt32? {
        nil
    }
}

public extension CoreAudioOutputSystem {
    /// Only the default output's ID, without reading the device list (S10: one per HUD step).
    func defaultOutput() -> AudioObjectID? {
        Self.defaultOutputID()
    }

    /// `kAudioDevicePropertyDataSource` on the output scope, where the device has one.
    func dataSource(of device: AudioObjectID) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
