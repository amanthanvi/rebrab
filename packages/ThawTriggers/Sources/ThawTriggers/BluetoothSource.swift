//
//  BluetoothSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import TriggersCore

/// Where Bluetooth access stands and how to ask for it. Reading the state asks nothing.
@MainActor
protocol BluetoothAuthorizing: AnyObject {
    var state: PermissionState { get }
    /// Asks macOS, which shows its prompt the first time. Calls `done` once the answer is known. A request made while
    /// another waits joins it, and every `done` is called.
    func request(then done: @escaping @MainActor () -> Void)
    /// If requests are waiting and macOS has since decided, ends them and calls each `done`. A request can be left
    /// waiting when macOS never reports again, as when Bluetooth is off.
    func settleIfDecided()
}

/// Where the Bluetooth address key is kept.
protocol BluetoothKeyStoring: AnyObject, Sendable {
    /// The key, made if there is none. Nil when it can't be had.
    func key() -> Data?
    /// Whether the key exists but can't be read without macOS asking the user, which Rebrab doesn't allow.
    var needsAuthentication: Bool { get }
    /// Forgets what was learned about the key, so the next read asks the keychain again.
    func invalidate()
    /// Deletes the key and makes a new one.
    func reset() -> BluetoothKeyReset
}

enum BluetoothKeyReset: Equatable {
    case done
    /// The old key couldn't be deleted, so nothing changed.
    case couldNotRemove
    /// The old key is gone and a new one couldn't be made yet.
    case couldNotCreate
}

/// A paired device as the system lists it. The address stays inside the source: it is hashed before anything else sees it.
struct BluetoothDeviceChoice: Equatable, Sendable {
    var address: String
    var name: String
}

/// A paired device as the editor lists it: the keyed hash a trigger keeps, the ID of the key that made it, and the name to show.
struct HashedBluetoothDevice: Equatable, Sendable {
    var addressHash: String
    var keyID: String
    var name: String
}

/// What the paired devices and their connections look like to the system.
@MainActor
protocol BluetoothBackend: AnyObject {
    func pairedDevices() -> [BluetoothDeviceChoice]
    /// Starts telling of each connection and disconnection, by normalized address.
    func start(onEvent: @escaping @MainActor (_ address: String, _ isConnected: Bool) -> Void)
    /// Reads the connected paired devices, by normalized address, and makes sure each has a disconnect watcher
    /// and no device that left keeps one. A device found here without a connect notice would otherwise
    /// stay connected for good.
    func resync() -> Set<String>
    func stop()
}

/// Which paired Bluetooth devices are connected, kept up to date from the system's connect and disconnect notices.
///
/// Nothing here touches the Bluetooth backend until access is allowed, so a trigger being previewed or saved
/// never causes a prompt by being read. Access is asked for only through ``requestAccess(then:)``, which the
/// manager calls when a trigger that needs it is saved, or the user presses the editor's button.
///
/// Nothing polls and nothing is read on every event: the devices are read when watching starts, when the Mac
/// wakes and when access is newly granted. An app coming to the front only reads the permission.
@MainActor
final class BluetoothSource {
    /// `connected` holds the keyed hashes of the connected devices, nil while they can't be read.
    typealias Report = @MainActor (_ permission: PermissionState, _ connected: BluetoothReading?) -> Void

    private let authorizer: any BluetoothAuthorizing
    private let backend: any BluetoothBackend
    private let hasher: BluetoothAddressHasher
    private let keys: (any BluetoothKeyStoring)?
    private var report: Report?
    /// The addresses of the connected devices. They never leave the source: only their hashes are reported.
    private var connected: Set<String> = []
    private var isWatching = false
    /// The permission as last acted on, so a read that finds it unchanged does nothing.
    private var lastState: PermissionState?

    init(authorizer: any BluetoothAuthorizing, backend: any BluetoothBackend, hasher: BluetoothAddressHasher) {
        self.authorizer = authorizer
        self.backend = backend
        self.hasher = hasher
        keys = nil
    }

    init(authorizer: any BluetoothAuthorizing, backend: any BluetoothBackend, keys: any BluetoothKeyStoring) {
        self.authorizer = authorizer
        self.backend = backend
        self.keys = keys
        hasher = BluetoothAddressHasher { keys.key() }
    }

    var permission: PermissionState {
        authorizer.state
    }

    /// Starts watching if Bluetooth is allowed; otherwise reports the permission and waits for it.
    func start(report: @escaping Report) {
        self.report = report
        lastState = nil
        reconcile()
    }

    func stop() {
        report = nil
        lastState = nil
        stopWatching()
    }

    /// Asks macOS while access hasn't been decided. `done` is called once the answer is in, with watching started if a
    /// trigger needs it and the answer was yes, and at once when the answer was already known.
    func requestAccess(then done: @escaping @MainActor () -> Void = {}) {
        guard authorizer.state == .notDetermined else {
            done()
            return
        }
        authorizer.request { [weak self] in
            self?.reconcile()
            done()
        }
    }

    /// Reads the permission again: it can change in System Settings with no notice. Called as an app comes to the
    /// front, so it reads nothing but the permission, and starts or stops watching only if that changed.
    func refresh() {
        authorizer.settleIfDecided()
        reconcile()
    }

    /// The Mac woke: reads the permission, and every connection again in case a notice was missed while it slept.
    func wake() {
        // The keychain may have been locked, or unlocked, while the Mac slept.
        keys?.invalidate()
        authorizer.settleIfDecided()
        if !reconcile() {
            resync()
        }
    }

    /// Reads every connection again.
    func resync() {
        guard isWatching, report != nil else { return }
        connected = backend.resync()
        reportConnected()
    }

    /// The ID of the key hashes are made with now, or nil when it can't be read from the keychain. The keychain isn't
    /// touched before Bluetooth is allowed, so nothing made for a trigger being edited creates the key early.
    var keyID: String? {
        authorizer.state.isGranted ? hasher.keyID : nil
    }

    /// Whether the key is in the keychain but can't be read without macOS asking: the login keychain is locked, or
    /// the key was made by a differently signed build.
    var keyNeedsAuthentication: Bool {
        authorizer.state.isGranted && keys?.needsAuthentication == true
    }

    /// Asks the keychain again, after it was unlocked or a key could not be had. Called by Refresh Devices.
    func refreshKey() {
        keys?.invalidate()
    }

    /// Deletes the key and makes a new one. Every saved device then needs choosing again.
    @discardableResult
    func resetKey() -> BluetoothKeyReset {
        let result = keys?.reset() ?? .couldNotRemove
        if result != .couldNotRemove {
            resync()
        }
        return result
    }

    /// The paired devices to choose from, each with its hash. Empty until Bluetooth is allowed, and while there is no
    /// key to hash with.
    func pairedDevices() -> [HashedBluetoothDevice] {
        guard authorizer.state.isGranted, let keyID else { return [] }
        return backend.pairedDevices().compactMap { device in
            hasher.hash(device.address).map { HashedBluetoothDevice(addressHash: $0, keyID: keyID, name: device.name) }
        }
    }

    private func reportConnected() {
        guard let report else { return }
        let hashes = connected.compactMap(hasher.hash)
        // A key that can't be read leaves the reading unknown, not empty.
        guard let keyID, hashes.count == connected.count else {
            report(.granted, nil)
            return
        }
        report(.granted, BluetoothReading(keyID: keyID, hashes: Set(hashes)))
    }

    /// Acts on the permission if it differs from the one last acted on. Returns whether it did.
    @discardableResult
    private func reconcile() -> Bool {
        guard let report else { return false }
        let state = authorizer.state
        guard state != lastState else { return false }
        lastState = state
        guard state.isGranted else {
            stopWatching()
            report(state, nil)
            return true
        }
        if !isWatching {
            isWatching = true
            backend.start { [weak self] address, isConnected in self?.apply(address, isConnected: isConnected) }
        }
        resync()
        return true
    }

    private func apply(_ address: String, isConnected: Bool) {
        guard isWatching, report != nil else { return }
        // Access can be taken away in System Settings with no notice, so each event checks it first.
        guard authorizer.state.isGranted else {
            reconcile()
            return
        }
        if isConnected {
            connected.insert(address)
        } else {
            connected.remove(address)
        }
        reportConnected()
    }

    private func stopWatching() {
        guard isWatching else { return }
        isWatching = false
        backend.stop()
        connected = []
    }
}

/// A source that sees no devices and asks for nothing, for views drawn where no real Bluetooth should be touched.
/// The module's window supplies the live one, so a view drawn without it, as in a render test, never reads the
/// Mac's real devices.
extension BluetoothSource {
    static let inert = BluetoothSource(authorizer: InertBluetoothAuthorizer(), backend: InertBluetoothBackend(), hasher: BluetoothAddressHasher { nil })
}

@MainActor
private final class InertBluetoothAuthorizer: BluetoothAuthorizing {
    let state = PermissionState.notDetermined
    func request(then _: @escaping @MainActor () -> Void) {}
    func settleIfDecided() {}
}

@MainActor
private final class InertBluetoothBackend: BluetoothBackend {
    func pairedDevices() -> [BluetoothDeviceChoice] {
        []
    }

    func start(onEvent _: @escaping @MainActor (String, Bool) -> Void) {}
    func resync() -> Set<String> {
        []
    }

    func stop() {}
}
