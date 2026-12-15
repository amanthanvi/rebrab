//
//  DeviceSources.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import TriggersCore

/// The sources for backups, the active screen, mirroring, camera and microphone, VPN, sound output, power state,
/// Spaces and Bluetooth. Each starts while an enabled trigger needs it and stops, with its reading cleared, when none does.
@MainActor
final class DeviceSources {
    typealias Report = @MainActor (_ change: (inout TriggerEnvironment) -> Void) -> Void

    private let report: Report
    private let timeMachine = TimeMachineWatcher()
    private let screen = ActiveScreenWatcher()
    private let recording = RecordingWatcher()
    private let vpn = VPNWatcher()
    private let audio = AudioOutputWatcher()
    private let powerState = PowerStateWatcher()
    private let spaces: ActiveSpaceWatcher
    let bluetooth: BluetoothSource
    private var bluetoothObservers: [NSObjectProtocol] = []
    private var running: Set<TriggerSourceKind> = []

    init(report: @escaping Report, spaces: ActiveSpaceWatcher, bluetooth: BluetoothSource = .live) {
        self.report = report
        self.spaces = spaces
        self.bluetooth = bluetooth
    }

    func configure(_ kinds: Set<TriggerSourceKind>) {
        let wanted = kinds.intersection([.timeMachine, .activeScreen, .recording, .vpn, .audio, .powerState, .space, .bluetooth])
        for kind in wanted.subtracting(running) { start(kind) }
        for kind in running.subtracting(wanted) { stop(kind) }
        running = wanted
    }

    private func start(_ kind: TriggerSourceKind) {
        switch kind {
        case .timeMachine:
            timeMachine.start { [report] reading in report { $0.isTimeMachineBackingUp = reading } }
        case .activeScreen:
            screen.start { [weak self] in self?.readScreen() }
            readScreen()
        case .recording:
            recording.start { [weak self] in self?.readRecording() }
            readRecording()
        case .vpn:
            vpn.start { [weak self] in self?.readVPN() }
            readVPN()
        case .audio:
            audio.start { [weak self] in self?.readAudio() }
            readAudio()
        case .powerState:
            powerState.start { [weak self] in self?.readPowerState() }
            readPowerState()
        case .space:
            spaces.start { [report] reading in report { $0.spaces = reading } }
        case .bluetooth:
            startBluetooth()
        default:
            break
        }
    }

    private func stop(_ kind: TriggerSourceKind) {
        switch kind {
        case .timeMachine:
            timeMachine.stop()
            report { $0.isTimeMachineBackingUp = nil }
        case .activeScreen:
            screen.stop()
            report { $0.activeScreenWidth = nil }
        case .recording:
            recording.stop()
            report {
                $0.isCameraInUse = nil
                $0.isMicrophoneInUse = nil
            }
        case .vpn:
            vpn.stop()
            report { $0.isVPNConnected = nil }
        case .audio:
            audio.stop()
            report { $0.audioOutput = nil }
        case .powerState:
            powerState.stop()
            report {
                $0.isLowPowerMode = nil
                $0.thermal = nil
            }
        case .space:
            spaces.stop()
            report { $0.spaces = nil }
        case .bluetooth:
            stopBluetooth()
        default:
            break
        }
    }

    // MARK: Bluetooth

    /// Watching starts only if Bluetooth is allowed already. Otherwise the permission is reported, and the
    /// watching begins when it is allowed: the prompt's answer, or a change in System Settings seen when the Mac
    /// wakes or an app comes to the front. Only the permission is read when an app comes to the front.
    private func startBluetooth() {
        bluetooth.start { [report] permission, connected in
            report {
                $0.permissions[.bluetooth] = permission
                $0.connectedBluetooth = connected
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        bluetoothObservers = [
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.bluetooth.wake() }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.bluetooth.refresh() }
            },
        ]
    }

    private func stopBluetooth() {
        bluetoothObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        bluetoothObservers = []
        bluetooth.stop()
        report { $0.connectedBluetooth = nil }
    }

    private func readScreen() {
        let width = ActiveScreenWatcher.readWidth()
        report { $0.activeScreenWidth = width }
    }

    private func readRecording() {
        let camera = RecordingWatcher.isCameraInUse()
        let microphone = RecordingWatcher.isMicrophoneInUse()
        report {
            $0.isCameraInUse = camera
            $0.isMicrophoneInUse = microphone
        }
    }

    private func readVPN() {
        let connected = vpn.read()
        report { $0.isVPNConnected = connected }
    }

    private func readAudio() {
        let output = AudioOutputWatcher.readDefault()
        report { $0.audioOutput = output }
    }

    private func readPowerState() {
        let state = PowerStateWatcher.read()
        report {
            $0.isLowPowerMode = state.lowPowerMode
            $0.thermal = state.thermal
        }
    }
}
