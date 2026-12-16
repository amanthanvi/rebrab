//
//  Condition+Devices.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension Condition {
    /// The readings of backups, screens, cameras, networks, sound, power state, Spaces and Bluetooth. Only Bluetooth needs a permission.
    func deviceTruth(in environment: TriggerEnvironment) -> Truth? {
        switch self {
        case let .timeMachine(condition): condition.evaluate(environment)
        case let .screenWidth(condition): condition.evaluate(environment)
        case let .screenSharing(condition): condition.evaluate(environment)
        case let .recording(condition): condition.evaluate(environment)
        case let .vpn(condition): environment.isVPNConnected.map { Truth($0 == condition.isConnected) } ?? .unknown
        case let .audioOutput(condition): environment.audioOutput.map { Truth($0.uid == condition.uid) } ?? .unknown
        case let .powerState(condition): condition.evaluate(environment)
        case let .activeSpace(condition): condition.evaluate(environment)
        case let .bluetooth(condition): condition.evaluate(environment)
        default: nil
        }
    }

    var deviceIsValid: Bool {
        switch self {
        case let .screenWidth(condition): ScreenWidthCondition.widthRange.contains(condition.minimumWidth)
        case let .audioOutput(condition): !condition.uid.isEmpty && !condition.name.isEmpty
        case let .activeSpace(condition): !condition.displayID.isEmpty && SpaceCondition.desktopRange.contains(condition.desktop)
        case let .bluetooth(condition): condition.isValid
        default: true
        }
    }

    var deviceSources: Set<TriggerSourceKind> {
        switch self {
        case .timeMachine: [.timeMachine]
        case .screenWidth: [.activeScreen]
        // Mirroring comes with the display list; the Screen Sharing agent shows among the running apps.
        case .screenSharing: [.displays, .apps]
        case .recording: [.recording]
        case .vpn: [.vpn]
        case .audioOutput: [.audio]
        case .powerState: [.powerState]
        case .activeSpace: [.space]
        case .bluetooth: [.bluetooth]
        default: []
        }
    }
}

extension TimeMachineCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        environment.isTimeMachineBackingUp.map { Truth($0 == isBackingUp) } ?? .unknown
    }

    /// Whether `tmutil status` says a backup is running: its old-style property list has a `Running = 1;` line.
    /// Nil when there is no such line, so an answer that is empty or garbled reads as unknown, not as no backup.
    public static func isBackingUp(statusOutput: String) -> Bool? {
        for line in statusOutput.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Running = ") {
                return trimmed.dropFirst("Running = ".count).trimmingCharacters(in: CharacterSet(charactersIn: " ;\"")) == "1"
            }
        }
        return nil
    }
}

extension VPNCondition {
    /// Whether a network interface is a tunnel such as a VPN makes: ppp, IPsec or a utun, tun or tap device.
    public static func isTunnel(interface name: String) -> Bool {
        ["utun", "ppp", "ipsec", "tun", "tap"].contains { name.hasPrefix($0) }
    }
}

extension ScreenWidthCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        guard let width = environment.activeScreenWidth, width.isFinite, width > 0 else { return .unknown }
        switch comparison {
        case .atLeast: return Truth(width >= minimumWidth)
        case .wider: return Truth(width > minimumWidth)
        case .narrower: return Truth(width < minimumWidth)
        }
    }
}

extension ScreenSharingCondition {
    /// The bundle identifier of the agent macOS Screen Sharing runs while someone is viewing this Mac.
    public static let agentBundleID = "com.apple.screensharing.agent"

    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        let mirroring = environment.isMirroring.map(Truth.init) ?? .unknown
        let viewed = environment.runningApps.map { Truth($0.contains(Self.agentBundleID)) } ?? .unknown
        let sharing = Truth.any([mirroring, viewed])
        return isSharing ? sharing : sharing.negated
    }
}

extension RecordingCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        let camera = environment.isCameraInUse.map(Truth.init) ?? .unknown
        let microphone = environment.isMicrophoneInUse.map(Truth.init) ?? .unknown
        switch kind {
        case .camera: return camera
        case .microphone: return microphone
        case .either: return Truth.any([camera, microphone])
        }
    }
}

extension PowerStateCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        switch kind {
        case .lowPowerMode: environment.isLowPowerMode.map(Truth.init) ?? .unknown
        case .thermalFair: environment.thermal.map { Truth($0 >= .fair) } ?? .unknown
        case .thermalSerious: environment.thermal.map { Truth($0 >= .serious) } ?? .unknown
        }
    }
}
