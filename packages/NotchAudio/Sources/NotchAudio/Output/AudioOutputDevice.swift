//
//  AudioOutputDevice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreAudio
import Foundation
import IOKit.ps

/// What kind of output a device is (NS-AUD-004), from its CoreAudio transport type, its output
/// streams' terminal types and its current data sources.
public enum AudioOutputKind: String, CaseIterable, Sendable {
    case builtInSpeakers
    case headphones
    case bluetooth
    case bluetoothHeadphones
    case airPlay
    case usb
    case thunderbolt
    case display
    /// A multi-output device the user made in Audio MIDI Setup: an aggregate whose devices
    /// play the same sound (stacked).
    case multiOutput
    /// An aggregate device the user made, whose devices' channels sit side by side.
    case aggregate
    /// One the system made itself.
    case autoAggregate
    case virtual
    case other

    /// The built-in device's data source while headphones are plugged in (`hdpn`).
    public static let headphonesDataSource: UInt32 = 0x6864_706E

    /// The kind for a device.
    /// - Routes and composites first, whatever plays at their end: Bluetooth (headphones when its
    ///   stream says so), AirPlay, aggregates (multi-output when `isStacked`) and virtual
    ///   devices, so a multi-output device that includes headphones isn't read as headphones.
    /// - Then the output streams' terminal types: wired headphones on Apple silicon are their own
    ///   built-in device whose stream ends in headphones, and USB-C headphones the same.
    /// - Then a headphones data source on the built-in device.
    /// - Then the transport, where USB or Thunderbolt ending in HDMI or DisplayPort (a dock or a
    ///   display) is a display.
    public static func from(transport: UInt32, terminalTypes: [UInt32] = [], dataSources: [UInt32] = [], isStacked: Bool = false) -> AudioOutputKind {
        let endsInHeadphones = terminalTypes.contains(kAudioStreamTerminalTypeHeadphones)
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return endsInHeadphones ? .bluetoothHeadphones : .bluetooth
        case kAudioDeviceTransportTypeAggregate:
            return isStacked ? .multiOutput : .aggregate
        default:
            if let composite = composites[transport] {
                return composite
            }
        }
        if endsInHeadphones {
            return .headphones
        }
        if transport == kAudioDeviceTransportTypeBuiltIn, dataSources.contains(headphonesDataSource) {
            return .headphones
        }
        let endsInDisplay = terminalTypes.contains(kAudioStreamTerminalTypeHDMI) || terminalTypes.contains(kAudioStreamTerminalTypeDisplayPort)
        if endsInDisplay, [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt].contains(transport) {
            return .display
        }
        return transports[transport] ?? (endsInDisplay ? .display : .other)
    }

    /// Routes and composites, read before any terminal type.
    private static let composites: [UInt32: AudioOutputKind] = [
        kAudioDeviceTransportTypeAirPlay: .airPlay,
        kAudioDeviceTransportTypeAutoAggregate: .autoAggregate,
        kAudioDeviceTransportTypeVirtual: .virtual,
    ]

    /// The kind from the transport alone, once nothing more telling is known.
    private static let transports: [UInt32: AudioOutputKind] = [
        kAudioDeviceTransportTypeBuiltIn: .builtInSpeakers,
        kAudioDeviceTransportTypeUSB: .usb,
        kAudioDeviceTransportTypeThunderbolt: .thunderbolt,
        kAudioDeviceTransportTypeHDMI: .display,
        kAudioDeviceTransportTypeDisplayPort: .display,
    ]

    /// The kind in words, shown under the device's name.
    public var label: String {
        String(localized: labelResource)
    }

    /// The English key doubles as a fixed diagnostic category, never a user's device name.
    var labelResource: LocalizedStringResource {
        switch self {
        case .builtInSpeakers: "Built-in speakers"
        case .headphones: "Headphones"
        case .bluetooth: "Bluetooth"
        case .bluetoothHeadphones: "Bluetooth headphones"
        case .airPlay: "AirPlay"
        case .usb: "USB"
        case .thunderbolt: "Thunderbolt"
        case .display: "Display"
        case .multiOutput: "Multi-output device"
        case .aggregate, .autoAggregate: "Aggregate device"
        case .virtual: "Virtual device"
        case .other: "Audio output"
        }
    }

    /// The SF Symbol for the kind, on this Mac.
    public var systemImage: String {
        systemImage(onLaptop: Self.isLaptop)
    }

    /// The SF Symbol for the kind: built-in speakers are a laptop's only on a laptop.
    public func systemImage(onLaptop: Bool) -> String {
        switch self {
        case .builtInSpeakers: onLaptop ? "laptopcomputer" : "hifispeaker"
        case .headphones, .bluetoothHeadphones: "headphones"
        case .bluetooth: "hifispeaker"
        case .airPlay: "airplayaudio"
        case .usb: "cable.connector"
        case .thunderbolt: "bolt.horizontal"
        case .display: "display"
        case .multiOutput, .aggregate, .autoAggregate: "rectangle.3.group"
        case .virtual: "waveform"
        case .other: "hifispeaker"
        }
    }

    /// Whether this Mac is a laptop: it has an internal battery. Read once.
    static let isLaptop: Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }()
}

/// One CoreAudio output device.
public struct AudioOutputDevice: Equatable, Identifiable, Sendable {
    public let id: AudioObjectID
    public var name: String
    public var kind: AudioOutputKind

    public init(id: AudioObjectID, name: String, kind: AudioOutputKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    /// A device from what CoreAudio reports, naming it after its kind when it has no name.
    public init(id: AudioObjectID, rawName: String?, transport: UInt32, terminalTypes: [UInt32] = [], dataSources: [UInt32] = [], isStacked: Bool = false) {
        let kind = AudioOutputKind.from(transport: transport, terminalTypes: terminalTypes, dataSources: dataSources, isStacked: isStacked)
        self.init(id: id, name: Self.displayName(rawName, kind: kind), kind: kind)
    }

    /// The name to show: CoreAudio's, trimmed, or the kind's label when it has none.
    public static func displayName(_ raw: String?, kind: AudioOutputKind) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? kind.label : trimmed
    }
}

/// The volume decisions: CoreAudio's scalar volume runs from 0 to 1.
public enum AudioOutputVolume {
    /// `value` within 0 to 1; 0 when it isn't a number.
    public static func clamp(_ value: Float) -> Float {
        value.isNaN ? 0 : min(max(value, 0), 1)
    }

    /// The speaker symbol for a volume, as the system's; muted shows as off whatever the level.
    public static func systemImage(for value: Float?, muted: Bool = false) -> String {
        guard let value, !muted else { return "speaker.slash" }
        switch clamp(value) {
        case 0: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}
