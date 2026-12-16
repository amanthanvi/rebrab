//
//  SystemActionEnvironment.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreAudio
import Darwin
import ThawModuleKit

/// The real Mac behind ActionEnvironment. Nothing asks for a permission until the action that needs it runs.
@MainActor
final class SystemActionEnvironment: ActionEnvironment {
    static let shared = SystemActionEnvironment()

    private static let backupKey = "Widgets.desktopIconsBackup"
    private static let finder = "com.apple.finder"
    /// NSAppleScript is used one script at a time.
    private static let appleScriptQueue = DispatchQueue(label: "com.amanthanvi.rebrab.widgets.applescript", qos: .utility)

    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    func beep() {
        NSSound.beep()
    }

    func openTrash() -> Bool {
        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".Trash"))
    }

    /// Starts the screen saver, which locks the Mac when the lock settings ask for a password at once.
    /// There is no public call that locks the screen itself.
    func startScreenSaver() -> Bool {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
    }

    /// The system login framework has no public equivalent for immediate lock. Resolve the same
    /// optional command as the user switching stand-in, only after the person confirms a press.
    /// It acts on the current session with the caller's privileges and may disappear on an OS update.
    func lockImmediately() -> Bool {
        typealias Lock = @convention(c) () -> Int32
        let path = "/System/Library/PrivateFrameworks/login.framework/login"
        guard let framework = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return false }
        defer { dlclose(framework) }
        guard let symbol = dlsym(framework, "SACLockScreenImmediate") else { return false }
        let lock = unsafeBitCast(symbol, to: Lock.self)
        return lock() == noErr
    }

    func setMuted(_ change: UtilityChange) -> Bool {
        var device = AudioObjectID(kAudioObjectUnknown)
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown
        else { return false }
        var mute = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &mute),
              AudioObjectIsPropertySettable(device, &mute, &settable) == noErr, settable.boolValue
        else { return false }
        var current: UInt32 = 0
        var valueSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &mute, 0, nil, &valueSize, &current) == noErr else { return false }
        var wanted: UInt32 = switch change {
        case .on: 1
        case .off: 0
        case .toggle: current == 0 ? 1 : 0
        }
        return AudioObjectSetPropertyData(device, &mute, 0, nil, valueSize, &wanted) == noErr
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func runAppleScript(_ source: String, timeout: TimeInterval) async -> AppleEventResult {
        let bounded = AppleScripts.bounded(source, timeout: timeout)
        return await withCheckedContinuation { continuation in
            Self.appleScriptQueue.async {
                var error: NSDictionary?
                guard let script = NSAppleScript(source: bounded) else {
                    continuation.resume(returning: .failed)
                    return
                }
                _ = script.executeAndReturnError(&error)
                guard let error else {
                    continuation.resume(returning: .done)
                    return
                }
                switch error[NSAppleScript.errorNumber] as? Int {
                // errAEEventNotPermitted: the person, or macOS, said no.
                case -1743: continuation.resume(returning: .notAuthorized)
                // errAETimeout: the app didn't answer in time.
                case -1712: continuation.resume(returning: .timedOut)
                default: continuation.resume(returning: .failed)
                }
            }
        }
    }

    func authorizeControl(of bundleID: String) async -> AppleEventResult {
        // An app that isn't running can't be asked, and asking through the request itself would put the question
        // inside its 5 s limit. It is started hidden first (System Events is the usual case on a first use).
        await launchHiddenIfNeeded(bundleID)
        return await withCheckedContinuation { continuation in
            Self.appleScriptQueue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                guard let address = target.aeDesc else {
                    continuation.resume(returning: .failed)
                    return
                }
                // Asks the person if macOS hasn't been asked before, and waits for the answer.
                let status = AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, true)
                switch status {
                case noErr: continuation.resume(returning: .done)
                case OSStatus(errAEEventNotPermitted): continuation.resume(returning: .notAuthorized)
                default: continuation.resume(returning: .failed)
                }
            }
        }
    }

    func controlConsent(of bundleID: String) async -> ControlConsent {
        // The app is started hidden first, as authorizeControl does, since a question about an app that isn't running has no answer.
        await launchHiddenIfNeeded(bundleID)
        return await withCheckedContinuation { continuation in
            Self.appleScriptQueue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                guard let address = target.aeDesc else {
                    continuation.resume(returning: .unknown)
                    return
                }
                // askUserIfNeeded is false: macOS answers from what it already knows and never shows the question.
                let status = AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, false)
                switch status {
                case noErr: continuation.resume(returning: .granted)
                case OSStatus(errAEEventNotPermitted): continuation.resume(returning: .denied)
                case OSStatus(errAEEventWouldRequireUserConsent): continuation.resume(returning: .wouldAsk)
                default: continuation.resume(returning: .unknown)
                }
            }
        }
    }

    private func launchHiddenIfNeeded(_ bundleID: String) async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        for _ in 0 ..< 100 where NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Whether this app may post events, asked without a prompt: Accessibility and the post-event access.
    func canPostEvents() -> Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    func isFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    func post(_ shortcut: KeyboardShortcut) -> ShortcutPost {
        // A key that isn't a character has the same code on every layout, so it needs no layout to be read.
        let code: CGKeyCode
        if let fixed = KeyboardShortcut.fixedKeyCodes[shortcut.key] {
            code = fixed
        } else {
            guard let layout = KeyboardLayoutTable.current() else { return .failed }
            switch shortcut.resolution(on: layout) {
            case let .key(found): code = found
            case .noSuchKey: return .noSuchKey(shortcut.key)
            case .needsShift: return .needsShift(shortcut.key)
            }
        }
        // A private event source, so keys the person is holding down right now don't mix into the shortcut.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { return .failed }
        down.flags = shortcut.flags
        up.flags = shortcut.flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return .posted
    }

    func readCreateDesktop() -> DesktopIconsPlan.Raw? {
        let value = CFPreferencesCopyValue("CreateDesktop" as CFString, Self.finder as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        switch value {
        case let flag as Bool where CFGetTypeID(value) == CFBooleanGetTypeID(): return .bool(flag)
        case let number as NSNumber:
            // A whole number is read back as one, so a restore writes the same type Finder had.
            return CFNumberIsFloatType(number) ? .number(number.doubleValue) : .integer(number.intValue)
        case let text as String: return .string(text)
        default: return nil
        }
    }

    func writeCreateDesktop(_ write: DesktopIconsPlan.Write) {
        let value: CFPropertyList? = switch write {
        case let .set(.bool(flag)): flag as CFBoolean
        case let .set(.number(number)): number as CFNumber
        case let .set(.integer(number)): number as CFNumber
        case let .set(.string(text)): text as CFString
        case .remove: nil
        }
        CFPreferencesSetValue("CreateDesktop" as CFString, value, Self.finder as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(Self.finder as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    func restartFinder() async -> Bool {
        await FinderRestart.run(RunningFinder())
    }

    /// The real Finder's processes.
    @MainActor
    private final class RunningFinder: FinderProcessControlling {
        private func applications() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: SystemActionEnvironment.finder)
        }

        func runningProcessIDs() -> Set<pid_t> {
            Set(applications().filter { !$0.isTerminated }.map(\.processIdentifier))
        }

        func terminate(_ pid: pid_t) {
            _ = applications().first { $0.processIdentifier == pid }?.terminate()
        }

        func forceTerminate(_ pid: pid_t) {
            _ = applications().first { $0.processIdentifier == pid }?.forceTerminate()
        }

        func launch() async {
            let configuration = NSWorkspace.OpenConfiguration()
            // Finder comes back behind what the person is doing, not in front of it.
            configuration.activates = false
            configuration.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), configuration: configuration
            )
        }
    }

    var desktopIconsBackup: DesktopIconsPlan.Backup? {
        get {
            UserDefaults.standard.data(forKey: Self.backupKey).flatMap { try? JSONDecoder().decode(DesktopIconsPlan.Backup.self, from: $0) }
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Self.backupKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.backupKey)
            }
        }
    }

    func confirm(title: String, message: String, confirmTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: String(localized: "Cancel"))
        // The destructive answer is marked and has no key equivalent, so no stray key picks it. Cancel answers Escape.
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = nil
        return AlertActivation().around { alert.runModal() } == .alertFirstButtonReturn
    }

    func runProgram(_ path: String, timeout: TimeInterval) async -> Bool {
        await BoundedCommand.run([path], timeout: timeout) != nil
    }
}
