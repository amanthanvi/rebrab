//
//  ProfileSwitchRunnerTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AutomationCore
import Foundation
import Testing
import ThawModuleKit

@MainActor
@Suite("Profile switch runner")
struct ProfileSwitchRunnerTests {
    private func makeEvent(
        switchID: UUID = UUID(),
        profileID: UUID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
        profileName: String = "Work",
        previousProfileID: UUID? = nil,
        previousProfileName: String? = nil
    ) -> ProfileSwitch {
        ProfileSwitch(
            switchID: switchID,
            profileID: profileID,
            profileName: profileName,
            previousProfileID: previousProfileID,
            previousProfileName: previousProfileName
        )
    }

    private func configuration(profileID: UUID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!) -> HookConfiguration {
        HookConfiguration(
            globalPreHook: HookScript(path: "/global-pre"),
            globalPostHook: HookScript(path: "/global-post"),
            profileHooks: [profileID: ProfileAutomation(
                preHook: HookScript(path: "/profile-pre"),
                postHook: HookScript(path: "/profile-post")
            )]
        )
    }

    /// Records each script the runner asks for, with the context it passed.
    @MainActor
    final class Recorder {
        var runs: [(path: String, context: HookRunner.Context)] = []
    }

    @Test("Zen cancels queued trigger hooks while a manual switch in the same queue still runs")
    func zenProtectsManualHooks() async throws {
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if let hook { recorder.runs.append((hook.path, context)) }
        }
        let bridge = ScriptsHostEventBridge(runner: runner)
        let host = HostIncarnation(pid: 100, startTime: 123, pidVersion: 1)
        let manual = makeEvent()
        let trigger = ProfileSwitch(
            profileID: manual.profileID, profileName: "Trigger", previousProfileID: nil, previousProfileName: nil, triggerEpoch: UUID()
        )
        for (index, event) in [trigger, manual].enumerated() {
            for (offset, phase) in [ProfileSwitch.Phase.willApply, .didApply].enumerated() {
                let frame = ModuleHostEvent.profileSwitch(sequence: UInt64(2 * index + offset + 1), switchID: event.switchID, phase: phase, event: event)
                let line = try #require(ModuleEventFraming.encode(frame))
                let decoded = try #require(ModuleEventFraming.decodeHostEvent(from: line))
                bridge.handle(decoded, from: host)
            }
        }
        let invalidation = try #require(ModuleEventFraming.encode(ModuleHostEvent.invalidateTriggerHooks(sequence: 5)))
        bridge.handle(try #require(ModuleEventFraming.decodeHostEvent(from: invalidation)), from: host)
        await runner.handle(.willApply, makeEvent(profileName: "Next")).value
        #expect(recorder.runs.map(\.context.profileName) == ["Work", "Work", "Work", "Work", "Next", "Next"])
    }

    @Test("Before a switch the global script runs, then the profile's")
    func runsPreHooksInOrder() async {
        let event = makeEvent()
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if let hook {
                recorder.runs.append((hook.path, context))
            }
        }

        await runner.handle(.willApply, event).value

        #expect(recorder.runs.map(\.path) == ["/global-pre", "/profile-pre"])
        #expect(recorder.runs.map(\.context.scope) == [.global, .profile])
        #expect(recorder.runs.allSatisfy { $0.context.phase == .pre && $0.context.profileName == "Work" })
    }

    @Test("After a matching willApply the profile's post script runs, then the global one")
    func runsPostHooksInReverseOrder() async {
        let event = makeEvent()
        let recorder = Recorder()
        let config = HookConfiguration(
            globalPostHook: HookScript(path: "/global-post"),
            profileHooks: [event.profileID: ProfileAutomation(postHook: HookScript(path: "/profile-post"))]
        )
        let runner = ProfileSwitchRunner(configuration: { config }) { hook, context in
            if let hook {
                recorder.runs.append((hook.path, context))
            }
        }

        await runner.handle(.willApply, event).value
        await runner.handle(.didApply, event).value

        #expect(recorder.runs.map(\.path) == ["/profile-post", "/global-post"])
        #expect(recorder.runs.allSatisfy { $0.context.phase == .post })
    }

    @Test("M7: didApply without a prior accepted willApply for the same switchID is ignored")
    func didApplyWithoutMatchingWillApplyIsIgnored() async {
        let event = makeEvent()
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if let hook { recorder.runs.append((hook.path, context)) }
        }

        await runner.handle(.didApply, event).value
        #expect(recorder.runs.isEmpty)

        // A didApply with a different switchID than the accepted willApply is also ignored.
        await runner.handle(.willApply, event).value
        let mismatched = makeEvent(switchID: UUID(), profileID: event.profileID, profileName: "Work")
        await runner.handle(.didApply, mismatched).value
        #expect(recorder.runs.map(\.path) == ["/global-pre", "/profile-pre"])
    }

    @Test("Duplicate switchID phases never replay hooks")
    func duplicateSwitchIDAndDuplicateReadyNeverReplayHooks() async {
        let event = makeEvent()
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if let hook { recorder.runs.append((hook.path, context)) }
        }

        await runner.handle(.willApply, event).value
        await runner.handle(.willApply, event).value
        await runner.handle(.didApply, event).value
        await runner.handle(.didApply, event).value

        #expect(recorder.runs.map(\.path) == ["/global-pre", "/profile-pre", "/profile-post", "/global-post"])
    }

    @Test("A superseded switchID ignores a late didApply")
    func supersededSwitchIDIgnoresLateDidApply() async {
        let first = makeEvent(profileName: "Work")
        let second = makeEvent(profileID: UUID(), profileName: "Home", previousProfileID: first.profileID, previousProfileName: "Work")
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if let hook { recorder.runs.append((hook.path, context)) }
        }

        await runner.handle(.willApply, first).value
        await runner.handle(.willApply, second).value
        // Late didApply for `first` must be ignored because `second` superseded it.
        await runner.handle(.didApply, first).value
        // didApply for `second` still runs cleanly.
        await runner.handle(.didApply, second).value

        #expect(recorder.runs.filter { $0.context.phase == .post && $0.context.profileName == "Work" }.isEmpty)
        #expect(recorder.runs.filter { $0.context.phase == .post && $0.context.profileName == "Home" }.map(\.path) == ["/global-post"])
    }

    @Test("Opus B-2: once a switch's didApply is accepted, a newer switch does not cancel its still-running pre-hooks")
    func acceptedSwitchPreHooksAreNotCancelledByNewerSwitch() async {
        let event = makeEvent()
        let next = makeEvent(profileID: UUID(), profileName: "Home", previousProfileID: event.profileID, previousProfileName: "Work")
        var firstPreWasCancelled: Bool?
        var ran: [(HookPhase, String)] = []
        let (preEntered, markPreEntered) = AsyncStream<Void>.makeStream()
        let (releasePre, finishPre) = AsyncStream<Void>.makeStream()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { _, context in
            if context.phase == .pre, context.profileName == "Work", firstPreWasCancelled == nil {
                markPreEntered.yield()
                markPreEntered.finish()
                for await _ in releasePre {}
                firstPreWasCancelled = Task.isCancelled
            }
            ran.append((context.phase, context.profileName))
        }

        let firstPre = runner.handle(.willApply, event)
        for await _ in preEntered {}
        let firstPost = runner.handle(.didApply, event)
        let nextPre = runner.handle(.willApply, next)
        let nextPost = runner.handle(.didApply, next)
        await Task.yield()
        finishPre.finish()
        await firstPre.value
        await firstPost.value
        await nextPre.value
        await nextPost.value

        #expect(firstPreWasCancelled == false)
        #expect(ran.filter { $0.1 == "Work" && $0.0 == .pre }.count == 2)
        #expect(ran.filter { $0.1 == "Work" && $0.0 == .post }.count == 2)
        #expect(ran.filter { $0.1 == "Home" && $0.0 == .pre }.count == 1)
        #expect(ran.filter { $0.1 == "Home" && $0.0 == .post }.count == 1)
    }

    @Test("After-switch scripts wait for the before-switch scripts still running")
    func postWaitsForPre() async {
        let event = makeEvent()
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if context.phase == .pre {
                await Task.yield()
            }
            if let hook {
                recorder.runs.append((hook.path, context))
            }
        }

        _ = runner.handle(.willApply, event)
        await runner.handle(.didApply, event).value

        #expect(recorder.runs.map(\.path) == ["/global-pre", "/profile-pre", "/profile-post", "/global-post"])
    }

    @Test("A new switch cancels the scripts of the one before it")
    func newSwitchCancelsTheOld() async {
        let event = makeEvent()
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            guard let hook else { return }
            if hook.path == "/global-pre", context.profileName == "Work" {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled {
                    return
                }
            }
            recorder.runs.append((hook.path, context))
        }
        let next = makeEvent(profileID: UUID(), profileName: "Home", previousProfileID: event.profileID, previousProfileName: "Work")

        let first = runner.handle(.willApply, event)
        await runner.handle(.willApply, next).value
        await first.value

        #expect(recorder.runs.map(\.path) == ["/global-pre"])
        #expect(recorder.runs.first?.context.profileName == "Home")
    }

    @Test("A profile hook turned off while the global hook runs is skipped")
    func skipsHookDisabledWhileWaiting() async {
        let event = makeEvent()
        var config = configuration()
        let runner = ProfileSwitchRunner(configuration: { config }) { hook, _ in
            if hook?.path == "/global-pre" {
                config.profileHooks[event.profileID]?.preHook?.isEnabled = false
            } else {
                Issue.record("The disabled profile hook ran")
            }
        }

        await runner.handle(.willApply, event).value
    }

    @Test("A hook that was off when queued cannot run after it is turned on")
    func skipsHookEnabledAfterQueueing() async {
        let event = makeEvent()
        var config = HookConfiguration(
            globalPostHook: HookScript(path: "/global-post"),
            profileHooks: [event.profileID: ProfileAutomation(postHook: HookScript(path: "/profile-post", isEnabled: false))]
        )
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { config }) { hook, context in
            if let hook { recorder.runs.append((hook.path, context)) }
        }

        await runner.handle(.willApply, event).value
        let task = runner.handle(.didApply, event)
        config.profileHooks[event.profileID]?.postHook?.isEnabled = true
        await task.value

        #expect(recorder.runs.map(\.path) == ["/global-post"])
    }

    @Test("Replacing a hook path after the event does not run either path")
    func skipsHookReplacedWhileWaiting() async {
        let event = makeEvent()
        var config = configuration()
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { config }) { hook, context in
            guard let hook else { return }
            recorder.runs.append((hook.path, context))
            if hook.path == "/global-pre" {
                config.profileHooks[event.profileID]?.preHook?.path = "/replacement"
            }
        }

        await runner.handle(.willApply, event).value

        #expect(recorder.runs.map(\.path) == ["/global-pre"])
    }

    @Test("Choosing the same path cannot authorize an earlier event")
    func selectionAfterQueueing() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "hook-\(UUID())")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var config = HookConfiguration(globalPreHook: HookScript(path: file.path))
        let runner = ProfileSwitchRunner(configuration: { config }) { _, _ in
            Issue.record("The file had not been chosen when the switch began")
        }
        let task = runner.handle(.willApply, makeEvent())
        config.globalPreHook = HookScript(choosing: file)
        await task.value
    }

    @Test("A profile with no scripts of its own runs only the global ones")
    func profileWithoutHooks() async {
        let recorder = Recorder()
        let runner = ProfileSwitchRunner(configuration: { configuration() }) { hook, context in
            if let hook {
                recorder.runs.append((hook.path, context))
            }
        }
        let other = makeEvent(profileID: UUID(), profileName: "Home")

        await runner.handle(.willApply, other).value

        #expect(recorder.runs.map(\.path) == ["/global-pre"])
    }

    @Test("Sol B4 & Opus B-2: burst of matched willApply/didApply pairs runs every accepted pre- and post-hook in order")
    func burstOfMatchedPairsRunsEveryAcceptedPostHookInOrder() async {
        let recorder = Recorder()
        let config = HookConfiguration(
            globalPreHook: HookScript(path: "/global-pre"),
            globalPostHook: HookScript(path: "/global-post")
        )
        let runner = ProfileSwitchRunner(configuration: { config }) { hook, context in
            if let hook {
                recorder.runs.append((hook.path, context))
            }
        }

        var lastTask: Task<Void, Never>?
        for idx in 0 ..< 8 {
            let event = makeEvent(profileID: UUID(), profileName: "P\(idx)")
            runner.handle(.willApply, event)
            lastTask = runner.handle(.didApply, event)
        }
        await lastTask?.value

        let pres = recorder.runs.filter { $0.context.phase == .pre }.map(\.context.profileName)
        let posts = recorder.runs.filter { $0.context.phase == .post }.map(\.context.profileName)
        let expected = (0 ..< 8).map { "P\($0)" }
        #expect(pres == expected, "Accepted switches in a burst must not cancel their pre-hooks")
        #expect(posts == expected)
    }
}
