//
//  DeviceConditionEditors.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI
import TriggersCore

extension Binding where Value == Condition {
    /// The payload of one kind of condition as its own binding, so a kind's editor needs no case matching.
    func payload<T: Sendable>(_ extract: @escaping @Sendable (Condition) -> T?, _ wrap: @escaping @Sendable (T) -> Condition, default fallback: T) -> Binding<T> {
        Binding<T>(get: { extract(wrappedValue) ?? fallback }, set: { wrappedValue = wrap($0) })
    }
}

/// The settings of the conditions about backups, screens, camera and microphone, VPN, sound, power state, desktops
/// and Bluetooth. Only Bluetooth asks macOS for a permission.
struct DeviceConditionEditor: View {
    @Binding var condition: Condition
    let manager: TriggersManager

    var body: some View {
        switch condition {
        case .timeMachine:
            TimeMachineEditor(value: $condition.payload({ if case let .timeMachine(c) = $0 { c } else { nil } }, Condition.timeMachine, default: .init()))
        case .screenWidth:
            ScreenWidthEditor(
                value: $condition.payload({ if case let .screenWidth(c) = $0 { c } else { nil } }, Condition.screenWidth, default: .init()),
                currentWidth: manager.environment.activeScreenWidth
            )
        case .screenSharing:
            ScreenSharingEditor(value: $condition.payload({ if case let .screenSharing(c) = $0 { c } else { nil } }, Condition.screenSharing, default: .init()))
        case .recording:
            RecordingEditor(value: $condition.payload({ if case let .recording(c) = $0 { c } else { nil } }, Condition.recording, default: .init()))
        case .vpn:
            VPNEditor(value: $condition.payload({ if case let .vpn(c) = $0 { c } else { nil } }, Condition.vpn, default: .init()))
        case .audioOutput:
            AudioOutputEditor(value: $condition.payload({ if case let .audioOutput(c) = $0 { c } else { nil } }, Condition.audioOutput, default: .init()))
        case .powerState:
            PowerStateEditor(value: $condition.payload({ if case let .powerState(c) = $0 { c } else { nil } }, Condition.powerState, default: .init()))
        case .activeSpace:
            SpaceEditor(
                value: $condition.payload({ if case let .activeSpace(c) = $0 { c } else { nil } }, Condition.activeSpace, default: .init()),
                spaces: manager.environment.spaces
            )
        case .bluetooth:
            BluetoothEditor(value: $condition.payload({ if case let .bluetooth(c) = $0 { c } else { nil } }, Condition.bluetooth, default: .init()), manager: manager)
        default:
            EmptyView()
        }
    }
}

private struct Note: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
    }
}

private struct TimeMachineEditor: View {
    @Binding var value: TimeMachineCondition

    var body: some View {
        Picker("Time Machine", selection: $value.isBackingUp) {
            Text("Is backing up").tag(true)
            Text("Is not backing up").tag(false)
        }
        .accessibilityLabel("Time Machine condition")
        Note("Rebrab asks macOS about the backup every 30 seconds while this trigger is on, and not while the screens sleep. It needs no permission.")
    }
}

private struct ScreenWidthEditor: View {
    @Binding var value: ScreenWidthCondition
    let currentWidth: Double?

    var body: some View {
        Picker("Active screen width", selection: $value.comparison) {
            Text("At least").tag(ScreenWidthCondition.Comparison.atLeast)
            Text("Wider than").tag(ScreenWidthCondition.Comparison.wider)
            Text("Narrower than").tag(ScreenWidthCondition.Comparison.narrower)
        }
        HStack {
            TextField("Points", value: $value.minimumWidth, format: .number.precision(.fractionLength(0)))
                .accessibilityLabel("Screen width in points")
            Stepper("Points", value: $value.minimumWidth, in: ScreenWidthCondition.widthRange)
                .labelsHidden()
                .accessibilityValue("\(value.minimumWidth) points")
        }
        if !ScreenWidthCondition.widthRange.contains(value.minimumWidth) {
            Note("Choose a width between 640 and 16,384 points.")
        }
        if let currentWidth {
            Note("The active screen is \(Int(currentWidth)) points wide now.")
            Button("Use Current Width") { value.minimumWidth = currentWidth }
                .disabled(!ScreenWidthCondition.widthRange.contains(currentWidth))
        }
        Note("The screen the menu bar is active on, as macOS counts its width in points: about 1512 for a 14-inch MacBook Pro and 2560 for a 27-inch display.")
    }
}

private struct ScreenSharingEditor: View {
    @Binding var value: ScreenSharingCondition

    var body: some View {
        Picker("Screen", selection: $value.isSharing) {
            Text("Is shared or mirrored").tag(true)
            Text("Is not shared or mirrored").tag(false)
        }
        .accessibilityLabel("Screen sharing condition")
        Note("Rebrab sees a display mirrored to another, and someone viewing this Mac through macOS Screen Sharing. It can't see a meeting app sharing a window or the screen.")
    }
}

private struct RecordingEditor: View {
    @Binding var value: RecordingCondition

    var body: some View {
        Picker("In use", selection: $value.kind) {
            Text("The camera or the microphone").tag(RecordingCondition.Kind.either)
            Text("The camera").tag(RecordingCondition.Kind.camera)
            Text("The microphone").tag(RecordingCondition.Kind.microphone)
        }
        .accessibilityLabel("Camera or microphone condition")
        Note("macOS tells Rebrab that something is using it, not what, and not what it records. This needs no camera or microphone access.")
    }
}

private struct VPNEditor: View {
    @Binding var value: VPNCondition

    var body: some View {
        Picker("VPN", selection: $value.isConnected) {
            Text("Is connected").tag(true)
            Text("Is not connected").tag(false)
        }
        .accessibilityLabel("VPN condition")
        Note("Rebrab looks for the network interface a VPN sets up. It never reads the VPN's name or where it connects.")
    }
}

struct AudioOutputEditor: View {
    @Binding var value: AudioOutputCondition
    /// Lists the output devices; tests count the reads.
    var readDevices: @MainActor () -> [AudioOutputReading] = { AudioOutputWatcher.outputDevices() }
    @State private var devices: [AudioOutputReading] = []

    private var choices: [AudioOutputReading] {
        let chosen = value.uid.isEmpty ? [] : [AudioOutputReading(uid: value.uid, name: value.name)]
        return devices + chosen.filter { chosen in !devices.contains { $0.uid == chosen.uid } }
    }

    var body: some View {
        Picker("Sound plays through", selection: Binding(
            get: { value.uid },
            set: { uid in
                if let device = choices.first(where: { $0.uid == uid }) {
                    value = AudioOutputCondition(uid: device.uid, name: device.name)
                } else {
                    value = AudioOutputCondition()
                }
            }
        )) {
            if value.uid.isEmpty {
                Text("Choose a device").tag("")
            }
            ForEach(choices, id: \.uid) { device in
                Text(device.name).tag(device.uid)
            }
        }
        .accessibilityLabel("Sound output device")
        .onAppear { devices = readDevices() }
        // A device connected, or a Bluetooth grant answered, while the editor was open is listed on the way back.
        .onReturnToModule { devices = readDevices() }
        Button("Refresh Devices") { devices = readDevices() }
            .accessibilityLabel("Refresh the list of sound devices")
        Note("The device is told apart by its identifier, so renaming it keeps the trigger working. It must be the device macOS is using for output.")
    }
}

private struct PowerStateEditor: View {
    @Binding var value: PowerStateCondition

    var body: some View {
        Picker("When", selection: $value.kind) {
            Text("Low Power Mode is on").tag(PowerStateCondition.Kind.lowPowerMode)
            Text("The Mac is running warm or hotter").tag(PowerStateCondition.Kind.thermalFair)
            Text("The Mac is running hot or hotter").tag(PowerStateCondition.Kind.thermalSerious)
        }
        .accessibilityLabel("Low Power Mode or heat condition")
        Note("Heat is the rating macOS gives: nominal, fair, serious or critical. Fair and serious are the ones that slow the Mac down.")
    }
}
