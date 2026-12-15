//
//  DeviceConditionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@Suite("Backup, screen, camera, network, sound and power conditions")
struct DeviceConditionTests {
    private func environment() -> TriggerEnvironment {
        TriggerEnvironment(now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    // MARK: Time Machine

    @Test("Time Machine: unknown until read, then yes or no, either way round")
    func timeMachine() {
        var env = environment()
        let backingUp = Condition.timeMachine(.init(isBackingUp: true))
        let idle = Condition.timeMachine(.init(isBackingUp: false))
        #expect(backingUp.evaluate(in: env) == .unknown)
        env.isTimeMachineBackingUp = true
        #expect(backingUp.evaluate(in: env) == .yes)
        #expect(idle.evaluate(in: env) == .no)
        env.isTimeMachineBackingUp = false
        #expect(backingUp.evaluate(in: env) == .no)
        #expect(idle.evaluate(in: env) == .yes)
        #expect(backingUp.sources == [.timeMachine])
        #expect(backingUp.requiredPermissions.isEmpty)
    }

    @Test("tmutil status: the Running line decides, and an unreadable answer is unknown, not no backup", arguments: [
        ("Backup session status:\n{\n    BackupPhase = Copying;\n    Percent = \"0.5\";\n    Running = 1;\n}", true as Bool?),
        ("Backup session status:\n{\n    ClientID = \"com.apple.backupd\";\n    Running = 0;\n}", false as Bool?),
        ("", nil),
        ("garbage", nil),
    ])
    func tmutil(output: String, expected: Bool?) {
        #expect(TimeMachineCondition.isBackingUp(statusOutput: output) == expected)
    }

    // MARK: Screens

    @Test("Screen width: at least the chosen width, unknown before the screen is read")
    func screenWidth() {
        var env = environment()
        let wide = Condition.screenWidth(.init(minimumWidth: 2560))
        #expect(wide.evaluate(in: env) == .unknown)
        env.activeScreenWidth = 2559
        #expect(wide.evaluate(in: env) == .no)
        env.activeScreenWidth = 2560
        #expect(wide.evaluate(in: env) == .yes)
        #expect(wide.sources == [.activeScreen])
        #expect(Condition.screenWidth(.init(minimumWidth: 100)).isValid == false)
        #expect(Condition.screenWidth(.init(minimumWidth: 99999)).isValid == false)
        #expect(wide.isValid)
    }

    @Test("Sharing: mirroring or a viewer on Screen Sharing; a half-known answer is unknown, not no")
    func screenSharing() {
        var env = environment()
        let sharing = Condition.screenSharing(.init(isSharing: true))
        let notSharing = Condition.screenSharing(.init(isSharing: false))
        #expect(sharing.evaluate(in: env) == .unknown)
        env.isMirroring = false
        #expect(sharing.evaluate(in: env) == .unknown, "The running apps haven't been read")
        env.runningApps = []
        #expect(sharing.evaluate(in: env) == .no)
        #expect(notSharing.evaluate(in: env) == .yes)
        env.runningApps = [ScreenSharingCondition.agentBundleID]
        #expect(sharing.evaluate(in: env) == .yes)
        #expect(notSharing.evaluate(in: env) == .no)
        env.runningApps = []
        env.isMirroring = true
        #expect(sharing.evaluate(in: env) == .yes)
        env.isMirroring = nil
        env.runningApps = [ScreenSharingCondition.agentBundleID]
        #expect(sharing.evaluate(in: env) == .yes, "One yes settles an any-of")
        #expect(sharing.sources == [.displays, .apps])
    }

    // MARK: Camera and microphone

    @Test("Camera, microphone, or either")
    func recording() {
        var env = environment()
        let camera = Condition.recording(.init(kind: .camera))
        let microphone = Condition.recording(.init(kind: .microphone))
        let either = Condition.recording(.init(kind: .either))
        #expect(either.evaluate(in: env) == .unknown)
        env.isCameraInUse = false
        env.isMicrophoneInUse = true
        #expect(camera.evaluate(in: env) == .no)
        #expect(microphone.evaluate(in: env) == .yes)
        #expect(either.evaluate(in: env) == .yes)
        env.isMicrophoneInUse = false
        #expect(either.evaluate(in: env) == .no)
        env.isMicrophoneInUse = nil
        #expect(either.evaluate(in: env) == .unknown)
        env.isCameraInUse = true
        #expect(either.evaluate(in: env) == .yes)
        #expect(either.sources == [.recording])
        #expect(either.requiredPermissions.isEmpty, "Reading that a device is running needs no camera or microphone access")
    }

    // MARK: VPN, sound output, power state

    @Test("VPN connected or not")
    func vpn() {
        var env = environment()
        #expect(Condition.vpn(.init()).evaluate(in: env) == .unknown)
        env.isVPNConnected = true
        #expect(Condition.vpn(.init(isConnected: true)).evaluate(in: env) == .yes)
        #expect(Condition.vpn(.init(isConnected: false)).evaluate(in: env) == .no)
        env.isVPNConnected = false
        #expect(Condition.vpn(.init(isConnected: false)).evaluate(in: env) == .yes)
        #expect(Condition.vpn(.init()).sources == [.vpn])
    }

    @Test("Sound output matches the device by its identifier, not its name")
    func audioOutput() {
        var env = environment()
        let speakers = Condition.audioOutput(.init(uid: "BuiltInSpeakerDevice", name: "MacBook Speakers"))
        #expect(speakers.evaluate(in: env) == .unknown)
        env.audioOutput = .init(uid: "BuiltInSpeakerDevice", name: "Renamed")
        #expect(speakers.evaluate(in: env) == .yes)
        env.audioOutput = .init(uid: "AirPods", name: "MacBook Speakers")
        #expect(speakers.evaluate(in: env) == .no)
        #expect(speakers.isValid)
        #expect(!Condition.audioOutput(.init()).isValid, "No device is chosen")
        #expect(speakers.sources == [.audio])
    }

    @Test("Low Power Mode and heat, with heat in steps")
    func powerState() {
        var env = environment()
        let lowPower = Condition.powerState(.init(kind: .lowPowerMode))
        let fair = Condition.powerState(.init(kind: .thermalFair))
        let serious = Condition.powerState(.init(kind: .thermalSerious))
        #expect(lowPower.evaluate(in: env) == .unknown)
        #expect(fair.evaluate(in: env) == .unknown)
        env.isLowPowerMode = true
        env.thermal = .fair
        #expect(lowPower.evaluate(in: env) == .yes)
        #expect(fair.evaluate(in: env) == .yes)
        #expect(serious.evaluate(in: env) == .no)
        env.thermal = .critical
        #expect(serious.evaluate(in: env) == .yes)
        env.thermal = .nominal
        #expect(fair.evaluate(in: env) == .no)
        env.isLowPowerMode = false
        #expect(lowPower.evaluate(in: env) == .no)
        #expect(lowPower.sources == [.powerState])
    }

    // MARK: Editing and saving

    @Test("Every new kind is in the editor, comes back from its draft, and says what it is")
    func draftsAndSummaries() throws {
        let kinds: [ConditionKind] = [.timeMachine, .screenWidth, .screenSharing, .recording, .vpn, .powerState]
        for kind in kinds {
            let condition = kind.condition
            #expect(ConditionKind(condition) == kind)
            #expect(condition.isValid)
            #expect(!condition.summary().isEmpty)
            let trigger = Trigger(condition: condition, actions: [.showHiddenSection])
            #expect(TriggerDraft(trigger).trigger == trigger)
        }
        #expect(ConditionKind(ConditionKind.audioOutput.condition) == .audioOutput)
        #expect(!ConditionKind.audioOutput.condition.isValid, "A device has to be chosen")
        let device = Condition.audioOutput(.init(uid: "x", name: "Studio Display Speakers"))
        #expect(device.summary() == "Sound plays through Studio Display Speakers")
        #expect(Condition.timeMachine(.init()).summary() == "Time Machine is backing up")
        #expect(Condition.powerState(.init(kind: .thermalSerious)).summary() == "The Mac is running hot")
    }

    @Test("The new conditions combine with the old, and their sources and permissions add up")
    func combining() {
        let combined = Condition.all([.vpn(.init()), .wifi(.init(kind: .connectedTo, networks: ["Home"])), .recording(.init())])
        #expect(combined.sources == [.vpn, .wifi, .recording])
        #expect(combined.requiredPermissions == [.location])
        var env = environment()
        env.isVPNConnected = true
        env.isCameraInUse = true
        #expect(combined.evaluate(in: env) == .unknown, "The Wi-Fi name is withheld, so the whole stays unknown")
        env.wifi = .connected(ssid: "Other")
        env.permissions[.location] = .granted
        #expect(combined.evaluate(in: env) == .no)
    }

    @Test("A trigger saved before reveal duration and cooldown existed reads as before")
    func oldTriggersDecode() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","name":"","isEnabled":true,"condition":{"focus":{"_0":{"isOn":true}}},\
        "actions":[{"showHiddenSection":{}}],"delaySeconds":5}
        """
        let trigger = try JSONDecoder().decode(Trigger.self, from: Data(json.utf8))
        #expect(trigger.revealDuration == .untilClears)
        #expect(trigger.cooldownSeconds == 0)
        #expect(trigger.delaySeconds == 5)
        let again = try JSONDecoder().decode(Trigger.self, from: JSONEncoder().encode(
            Trigger(condition: .vpn(.init()), actions: [.showHiddenSection], revealDuration: .forTime(seconds: 30), cooldownSeconds: 45)
        ))
        #expect(again.revealDuration == .forTime(seconds: 30))
        #expect(again.cooldownSeconds == 45)
    }

    @Test("Reveal time and cooldown have to be in range to save")
    func ranges() {
        func trigger(_ duration: RevealDuration, _ cooldown: Double) -> Trigger {
            Trigger(condition: .vpn(.init()), actions: [.showHiddenSection], revealDuration: duration, cooldownSeconds: cooldown)
        }
        #expect(trigger(.forTime(seconds: 30), 45).isValid)
        #expect(!trigger(.forTime(seconds: 0), 0).isValid)
        #expect(!trigger(.forTime(seconds: 4000), 0).isValid)
        #expect(!trigger(.forever, -1).isValid)
        #expect(!trigger(.forever, 4000).isValid)
        #expect(trigger(.forever, 3600).isValid)
    }
}
