//
//  RecordingWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreAudio
import CoreMediaIO
import Foundation

/// Hears when the camera or the microphone starts or stops being used, from the properties CoreMediaIO and
/// CoreAudio change when a device runs. It reads that something is running, never what it records, so it
/// needs neither Camera nor Microphone access. macOS names no app for the camera.
@MainActor
final class RecordingWatcher {
    private var onChange: (@MainActor () -> Void)?
    private var audioListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var systemAudioListener: AudioObjectPropertyListenerBlock?
    private var cameraListeners: [CMIOObjectID: CMIOObjectPropertyListenerBlock] = [:]
    private var systemCameraListener: CMIOObjectPropertyListenerBlock?

    func start(onChange: @escaping @MainActor () -> Void) {
        guard self.onChange == nil else { return }
        self.onChange = onChange
        var audio = Self.audioAddress(kAudioHardwarePropertyProcessObjectList)
        let audioBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.audioChanged() }
        }
        systemAudioListener = audioBlock
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &audio, .main, audioBlock)
        var camera = Self.cameraAddress(UInt32(kCMIOHardwarePropertyDevices))
        let cameraBlock: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.cameraChanged() }
        }
        systemCameraListener = cameraBlock
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &camera, .main, cameraBlock)
        audioChanged(notify: false)
        cameraChanged(notify: false)
    }

    func stop() {
        guard onChange != nil else { return }
        onChange = nil
        var audio = Self.audioAddress(kAudioHardwarePropertyProcessObjectList)
        if let systemAudioListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &audio, .main, systemAudioListener)
        }
        var running = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
        for (object, block) in audioListeners {
            AudioObjectRemovePropertyListenerBlock(object, &running, .main, block)
        }
        audioListeners = [:]
        systemAudioListener = nil
        var camera = Self.cameraAddress(UInt32(kCMIOHardwarePropertyDevices))
        if let systemCameraListener {
            CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &camera, .main, systemCameraListener)
        }
        var cameraRunning = Self.cameraAddress(UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for (device, block) in cameraListeners {
            CMIOObjectRemovePropertyListenerBlock(device, &cameraRunning, .main, block)
        }
        cameraListeners = [:]
        systemCameraListener = nil
    }

    // MARK: Following the lists

    /// The list of processes using audio changed, or one of them started or stopped listening: each process
    /// that is new gets its own listener, and the ones that left lose theirs.
    private func audioChanged(notify: Bool = true) {
        let processes = Set(Self.audioProcesses())
        var running = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
        for object in processes where audioListeners[object] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.onChange?() }
            }
            audioListeners[object] = block
            AudioObjectAddPropertyListenerBlock(object, &running, .main, block)
        }
        for (object, block) in audioListeners where !processes.contains(object) {
            AudioObjectRemovePropertyListenerBlock(object, &running, .main, block)
            audioListeners[object] = nil
        }
        if notify { onChange?() }
    }

    private func cameraChanged(notify: Bool = true) {
        let devices = Set(Self.cameraDevices())
        var running = Self.cameraAddress(UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for device in devices where cameraListeners[device] == nil {
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.onChange?() }
            }
            cameraListeners[device] = block
            CMIOObjectAddPropertyListenerBlock(device, &running, .main, block)
        }
        for (device, block) in cameraListeners where !devices.contains(device) {
            CMIOObjectRemovePropertyListenerBlock(device, &running, .main, block)
            cameraListeners[device] = nil
        }
        if notify { onChange?() }
    }

    // MARK: Reading

    static func isMicrophoneInUse() -> Bool {
        audioProcesses().contains { object in
            var address = audioAddress(kAudioProcessPropertyIsRunningInput)
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr && value != 0
        }
    }

    static func isCameraInUse() -> Bool {
        cameraDevices().contains { device in
            var address = cameraAddress(UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere))
            var value: UInt32 = 0
            var used: UInt32 = 0
            return CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr && value != 0
        }
    }

    private static func audioProcesses() -> [AudioObjectID] {
        var address = audioAddress(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = cameraAddress(UInt32(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else { return [] }
        return devices
    }

    private static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func cameraAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: selector,
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }
}
