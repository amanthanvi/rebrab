//
//  AudioOutputSystem.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AudioToolbox
import CoreAudio
import Foundation

/// What the outputs are, at one moment: an immutable snapshot for the main actor.
public struct AudioOutputState: Equatable, Sendable {
    /// The outputs to choose from: alive, allowed as the default output, with output channels.
    public var outputs: [AudioOutputDevice]
    /// The default output, read for itself even when it isn't one of `outputs`.
    public var current: AudioOutputDevice?
    public var volume: AudioOutputVolumeState

    public init(outputs: [AudioOutputDevice], current: AudioOutputDevice?, volume: AudioOutputVolumeState) {
        self.outputs = outputs
        self.current = current
        self.volume = volume
    }
}

/// The current output's volume, at one moment.
public struct AudioOutputVolumeState: Equatable, Sendable {
    /// From 0 to 1, or nil when the device has none to read.
    public var level: Float?
    /// Whether the level can be set here; some devices set it themselves.
    public var canSet: Bool
    public var isMuted: Bool
    /// Whether mute can be set here, so a slider move can unmute.
    public var canSetMute: Bool

    public init(level: Float?, canSet: Bool, isMuted: Bool, canSetMute: Bool = false) {
        self.level = level
        self.canSet = canSet
        self.isMuted = isMuted
        self.canSetMute = canSetMute
    }

    public static let none = AudioOutputVolumeState(level: nil, canSet: false, isMuted: false)
}

/// What a listener saw change.
public enum AudioOutputChange: Sendable {
    /// The default output, the device list, or the current device's data source: read it all.
    case devices
    /// Only the current device's volume or mute: read just that.
    case volume
}

/// The system's audio outputs, as the Audio Output module sees them: CoreAudio in the app, a
/// fake in tests.
///
/// Every call but `queue` happens on `queue`, one at a time, off the main thread: switching to
/// a Bluetooth or AirPlay device, or waking a USB interface, can block a CoreAudio call for a
/// second or more, and the notch runs in Rebrab's process, beside the menu bar.
public protocol AudioOutputSystem: AnyObject, Sendable {
    /// The one serial queue for every other call, and for the listeners' callbacks.
    var queue: DispatchQueue { get }
    func state() -> AudioOutputState
    func defaultOutput() -> AudioObjectID? // See AudioOutputSystem+Default.swift.
    func dataSource(of device: AudioObjectID) -> UInt32?
    func volumeState(of device: AudioObjectID) -> AudioOutputVolumeState
    /// Makes `device` the default output, if it's still one to choose. Returns whether
    /// CoreAudio took it.
    func setDefaultOutput(_ device: AudioObjectID) -> Bool
    func setVolume(_ volume: Float, of device: AudioObjectID) -> Bool
    func setMuted(_ muted: Bool, of device: AudioObjectID) -> Bool
    /// Calls `onChange`, on `queue`, when the outputs or the watched device change. Replaces
    /// any earlier observation.
    func observe(onChange: @escaping @Sendable (AudioOutputChange) -> Void)
    /// Watches `device` in place of the device watched before; the same device keeps its
    /// listeners.
    func watch(device: AudioObjectID?)
    /// Removes every listener, so the next `observe` and `watch` start afresh.
    func stopObserving()
}

/// CoreAudio's outputs. Property reads and writes need no permission or entitlement. Changes
/// come from property listeners on `queue`, so nothing runs while nothing changes.
public final class CoreAudioOutputSystem: AudioOutputSystem, @unchecked Sendable {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let output = kAudioObjectPropertyScopeOutput

    public let queue: DispatchQueue

    /// One listener, kept so it can be removed with the same block and queue.
    private struct Listener {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private struct Observation {
        var onChange: (@Sendable (AudioOutputChange) -> Void)?
        var systemListeners: [Listener] = []
        var deviceListeners: [Listener] = []
        var watched: AudioObjectID?
        /// Listeners added and removals that failed, since this system was made: for tests.
        var registrations = 0
        var failedRemovals = 0
    }

    /// Changed on `queue`, always under `lock`, which `deinit` also takes: it can run anywhere.
    private var observation = Observation()
    private let lock = NSLock()

    private func locked<R>(_ body: (inout Observation) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&observation)
    }

    public init(queue: DispatchQueue = DispatchQueue(label: "com.amanthanvi.rebrab.notch.audiooutput", qos: .userInitiated)) {
        self.queue = queue
    }

    deinit {
        let left = locked { state in
            defer {
                state.systemListeners = []
                state.deviceListeners = []
            }
            return state.systemListeners + state.deviceListeners
        }
        for var listener in left {
            AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, queue, listener.block)
        }
    }

    // MARK: Reading

    public func state() -> AudioOutputState {
        let outputs = Self.deviceIDs().filter(Self.isEligible).map(Self.device)
        let current = Self.defaultOutputID().map { id in outputs.first { $0.id == id } ?? Self.device(id) }
        return AudioOutputState(
            outputs: outputs,
            current: current,
            volume: current.map { volumeState(of: $0.id) } ?? .none
        )
    }

    /// The level comes from the virtual main volume, which CoreAudio synthesizes from the
    /// channel volumes for most devices, so no per-channel fallback is needed for now. A device
    /// with channel volumes and no virtual main volume shows no slider; reading the channels
    /// is a follow-up.
    public func volumeState(of device: AudioObjectID) -> AudioOutputVolumeState {
        var level: Float32 = 0
        let hasLevel = Self.read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, of: device, scope: Self.output, into: &level)
        var muted: UInt32 = 0
        let hasMute = Self.read(kAudioDevicePropertyMute, of: device, scope: Self.output, into: &muted)
        return AudioOutputVolumeState(
            level: hasLevel ? AudioOutputVolume.clamp(level) : nil,
            canSet: hasLevel && Self.isSettable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, of: device, scope: Self.output),
            isMuted: hasMute && muted != 0,
            canSetMute: hasMute && Self.isSettable(kAudioDevicePropertyMute, of: device, scope: Self.output)
        )
    }

    // MARK: Writing

    /// Only the default output: the system output, where alert sounds go, is never set. macOS
    /// sends alerts where the user chose under Sound › Sound Effects › "Play sound effects
    /// through"; with "Selected sound output device" they follow this switch, and a user who
    /// chose a fixed device keeps it.
    public func setDefaultOutput(_ device: AudioObjectID) -> Bool {
        guard device != kAudioObjectUnknown, Self.isEligible(device) else { return false }
        var device = device
        return Self.write(kAudioHardwarePropertyDefaultOutputDevice, of: Self.system, value: &device)
    }

    public func setVolume(_ volume: Float, of device: AudioObjectID) -> Bool {
        var volume = Float32(AudioOutputVolume.clamp(volume))
        return Self.write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, of: device, scope: Self.output, value: &volume)
    }

    public func setMuted(_ muted: Bool, of device: AudioObjectID) -> Bool {
        var value: UInt32 = muted ? 1 : 0
        return Self.write(kAudioDevicePropertyMute, of: device, scope: Self.output, value: &value)
    }

    // MARK: Listening

    public func observe(onChange: @escaping @Sendable (AudioOutputChange) -> Void) {
        stopObserving()
        let listeners = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices].compactMap {
            addListener($0, of: Self.system, scope: kAudioObjectPropertyScopeGlobal) { onChange(.devices) }
        }
        locked { state in
            state.onChange = onChange
            state.systemListeners = listeners
        }
    }

    public func watch(device: AudioObjectID?) {
        let (onChange, watched) = locked { ($0.onChange, $0.watched) }
        guard let onChange, device != watched else { return }
        attachDeviceListeners(device, onChange: onChange)
    }

    public func stopObserving() {
        let left = locked { state in
            defer {
                // The counts stay: they're the system's whole history, for tests.
                state.onChange = nil
                state.systemListeners = []
                state.deviceListeners = []
                state.watched = nil
            }
            return state.systemListeners + state.deviceListeners
        }
        remove(left)
    }

    /// Listens to `device`'s volume, mute, data source and control list. A control that
    /// appears late (the control list changes) gets its listener too: the device's listeners
    /// are attached again.
    private func attachDeviceListeners(_ device: AudioObjectID?, onChange: @escaping @Sendable (AudioOutputChange) -> Void) {
        let old = locked { state in
            defer {
                state.deviceListeners = []
                state.watched = device
            }
            return state.deviceListeners
        }
        remove(old)
        guard let device else { return }
        var listeners: [Listener] = []
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            if let listener = addListener(selector, of: device, scope: Self.output, { onChange(.volume) }) {
                listeners.append(listener)
            }
        }
        if let listener = addListener(kAudioDevicePropertyDataSource, of: device, scope: Self.output, { onChange(.devices) }) {
            listeners.append(listener)
        }
        if let listener = addListener(kAudioObjectPropertyControlList, of: device, scope: kAudioObjectPropertyScopeGlobal, { [weak self] in
            self?.controlListChanged(on: device)
        }) {
            listeners.append(listener)
        }
        locked { $0.deviceListeners = listeners }
    }

    /// A device's control list changed, as when a volume control appears late: listen to it
    /// again, reporting to the observation current now. A callback already queued for a device
    /// no longer watched, or after `stopObserving()`, does nothing, so it can't take the
    /// listeners from the device now watched or bring them back after a stop.
    func controlListChanged(on device: AudioObjectID) {
        let current = locked { $0.watched == device ? $0.onChange : nil }
        guard let onChange = current else { return }
        attachDeviceListeners(device, onChange: onChange)
        onChange(.volume)
    }

    /// The device watched now, and the listener bookkeeping, for tests.
    var watchedDevice: AudioObjectID? { locked { $0.watched } }
    var listenerCounts: (registrations: Int, failedRemovals: Int, live: Int) {
        locked { ($0.registrations, $0.failedRemovals, $0.systemListeners.count + $0.deviceListeners.count) }
    }

    private func addListener(
        _ selector: AudioObjectPropertySelector,
        of object: AudioObjectID,
        scope: AudioObjectPropertyScope,
        _ changed: @escaping @Sendable () -> Void
    ) -> Listener? {
        var address = Self.address(selector, scope: scope)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr else { return nil }
        locked { $0.registrations += 1 }
        return Listener(object: object, address: address, block: block)
    }

    private func remove(_ listeners: [Listener]) {
        var failed = 0
        for var listener in listeners {
            let status = AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, queue, listener.block)
            if status != noErr {
                failed += 1
            }
        }
        if failed > 0 {
            locked { $0.failedRemovals += failed }
        }
    }

    // MARK: Properties

    static func defaultOutputID() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard read(kAudioHardwarePropertyDefaultOutputDevice, of: system, into: &device), device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func deviceIDs() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        // The list can shrink between the two calls: keep only what was returned.
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// A device to offer: alive, allowed as the default output, and with output channels.
    private static func isEligible(_ device: AudioObjectID) -> Bool {
        var alive: UInt32 = 0
        var canBeDefault: UInt32 = 0
        return read(kAudioDevicePropertyDeviceIsAlive, of: device, into: &alive) && alive != 0
            && read(kAudioDevicePropertyDeviceCanBeDefaultDevice, of: device, scope: output, into: &canBeDefault) && canBeDefault != 0
            && outputChannels(device) > 0
    }

    private static func outputChannels(_ device: AudioObjectID) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: output)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func device(_ id: AudioObjectID) -> AudioOutputDevice {
        var transport: UInt32 = 0
        _ = read(kAudioDevicePropertyTransportType, of: id, into: &transport)
        let terminals = array(kAudioDevicePropertyStreams, of: id, scope: output).compactMap { stream -> UInt32? in
            var terminal: UInt32 = 0
            return read(kAudioStreamPropertyTerminalType, of: AudioObjectID(stream), into: &terminal) ? terminal : nil
        }
        return AudioOutputDevice(
            id: id,
            rawName: name(of: id),
            transport: transport,
            terminalTypes: terminals,
            dataSources: array(kAudioDevicePropertyDataSource, of: id, scope: output),
            isStacked: transport == kAudioDeviceTransportTypeAggregate && isStacked(id)
        )
    }

    /// Whether an aggregate device is stacked, as a multi-output device is: its devices play
    /// the same sound rather than adding channels. The SDK header's wording of this key reads
    /// the other way round; Audio MIDI Setup's Multi-Output Device sets it to 1. Unconfirmed on
    /// hardware here: the multi-output check is on the user's list.
    private static func isStacked(_ aggregate: AudioObjectID) -> Bool {
        var composition: Unmanaged<CFDictionary>?
        guard read(kAudioAggregateDevicePropertyComposition, of: aggregate, into: &composition),
              let value = composition?.takeRetainedValue() as? [String: Any]
        else { return false }
        return (value[kAudioAggregateDeviceIsStackedKey] as? NSNumber)?.boolValue ?? false
    }

    private static func name(of device: AudioObjectID) -> String? {
        var name: Unmanaged<CFString>?
        guard read(kAudioObjectPropertyName, of: device, into: &name) else { return nil }
        return name?.takeRetainedValue() as String?
    }

    /// A property that is an array of 32-bit values, read at its real size.
    private static func array(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope) -> [UInt32] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0
        else { return [] }
        var values = [UInt32](repeating: 0, count: Int(size) / MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &values) == noErr else { return [] }
        return Array(values.prefix(Int(size) / MemoryLayout<UInt32>.size))
    }

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func isSettable(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var address = address(selector, scope: scope)
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    private static func read<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, into value: inout T) -> Bool {
        var address = address(selector, scope: scope)
        guard AudioObjectHasProperty(object, &address) else { return false }
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    private static func write<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, value: inout T) -> Bool {
        var address = address(selector, scope: scope)
        let size = UInt32(MemoryLayout<T>.size)
        return AudioObjectSetPropertyData(object, &address, 0, nil, size, &value) == noErr
    }
}
