//
//  BluetoothLive.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreBluetooth
import Foundation
import IOBluetooth
import LocalAuthentication
import Security
import TriggersCore

extension BluetoothSource {
    /// The one source the module uses: the editor lists devices from it and the triggers read from it.
    static let live = BluetoothSource(authorizer: CoreBluetoothAuthorizer(), backend: IOBluetoothBackend(), keys: BluetoothKeychain.live)
}

/// Bluetooth access as CoreBluetooth reports it. Reading `CBManager.authorization` never prompts; creating a
/// manager does, once, so a manager is created only in ``request(then:)`` and dropped as soon as macOS has answered.
/// It never scans or connects: it is only how macOS is asked.
@MainActor
final class CoreBluetoothAuthorizer: NSObject, BluetoothAuthorizing, CBCentralManagerDelegate {
    private let authorization: () -> CBManagerAuthorization
    private let makeManager: (CBCentralManagerDelegate) -> AnyObject
    private var manager: AnyObject?
    private var completions: [@MainActor () -> Void] = []

    /// - Parameters:
    ///   - authorization: Reads macOS's answer.
    ///   - makeManager: Creates the manager that makes macOS ask. Tests replace it so none is ever created.
    init(
        authorization: @escaping () -> CBManagerAuthorization = { CBManager.authorization },
        makeManager: @escaping (CBCentralManagerDelegate) -> AnyObject = { delegate in
            // No power alert: if Bluetooth is off, Rebrab says nothing about it.
            CBCentralManager(delegate: delegate, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    ) {
        self.authorization = authorization
        self.makeManager = makeManager
    }

    var state: PermissionState {
        switch authorization() {
        case .allowedAlways: .granted
        case .denied: .denied
        case .restricted: .unavailable
        default: .notDetermined
        }
    }

    func request(then done: @escaping @MainActor () -> Void) {
        completions.append(done)
        guard manager == nil else { return }
        manager = makeManager(self)
    }

    nonisolated func centralManagerDidUpdateState(_: CBCentralManager) {
        Task { @MainActor [weak self] in self?.settleIfDecided() }
    }

    /// The state can be reported before the person has chosen, and not at all if Bluetooth is off, so this is also
    /// called whenever the permission is read again.
    func settleIfDecided() {
        guard manager != nil, authorization() != .notDetermined else { return }
        manager = nil
        let waiting = completions
        completions = []
        waiting.forEach { $0() }
    }
}

/// The paired devices and their connections, through IOBluetooth. It is used only once Bluetooth access is allowed.
///
/// IOBluetooth tells of every connection through one notification, and of a disconnection through one per device,
/// each fired once. So a disconnect notice is registered for each device as it connects, and by ``resync()`` for
/// each connected device that has none, such as a Low Energy one that connected without a notice and is found as
/// the Mac wakes. Nothing polls.
@MainActor
final class IOBluetoothBackend: NSObject, BluetoothBackend {
    private var onEvent: (@MainActor (String, Bool) -> Void)?
    private var connectNotice: IOBluetoothUserNotification?
    private var disconnectNotices: [String: IOBluetoothUserNotification] = [:]

    private static func devices() -> [IOBluetoothDevice] {
        IOBluetoothDevice.pairedDevices()?.compactMap { $0 as? IOBluetoothDevice } ?? []
    }

    private static func address(of device: IOBluetoothDevice) -> String? {
        device.addressString.flatMap(BluetoothCondition.normalized(address:))
    }

    func resync() -> Set<String> {
        var connected: Set<String> = []
        for device in Self.devices() where device.isConnected() {
            guard let address = Self.address(of: device) else { continue }
            connected.insert(address)
            if disconnectNotices[address] == nil {
                watchDisconnect(of: device)
            }
        }
        for address in Array(disconnectNotices.keys) where !connected.contains(address) {
            disconnectNotices[address]?.unregister()
            disconnectNotices[address] = nil
        }
        return connected
    }

    func pairedDevices() -> [BluetoothDeviceChoice] {
        Self.devices().compactMap { device in
            guard let address = Self.address(of: device) else { return nil }
            // Never the address in place of a name: a device without one gets a plain label.
            let name = device.name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Unnamed Bluetooth device")
            return BluetoothDeviceChoice(address: address, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func start(onEvent: @escaping @MainActor (String, Bool) -> Void) {
        guard connectNotice == nil else { return }
        self.onEvent = onEvent
        connectNotice = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceConnected(_:fromDevice:)))
    }

    func stop() {
        connectNotice?.unregister()
        connectNotice = nil
        disconnectNotices.values.forEach { $0.unregister() }
        disconnectNotices = [:]
        onEvent = nil
    }

    private func watchDisconnect(of device: IOBluetoothDevice) {
        guard let address = Self.address(of: device) else { return }
        disconnectNotices[address]?.unregister()
        disconnectNotices[address] = device.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:fromDevice:)))
    }

    // IOBluetooth can deliver these off the main thread (seen live on macOS 27.2, where asserting the main actor
    // here crashed the module), so each hops to the main queue before touching any state. They pass on only the
    // normalized address and never log it.
    @objc private nonisolated func deviceConnected(_: IOBluetoothUserNotification, fromDevice device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let address = Self.address(of: device) else { return }
                self.watchDisconnect(of: device)
                self.onEvent?(address, true)
            }
        }
    }

    @objc private nonisolated func deviceDisconnected(_: IOBluetoothUserNotification, fromDevice device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let address = Self.address(of: device) else { return }
                self.disconnectNotices[address] = nil
                self.onEvent?(address, false)
            }
        }
    }
}

/// What reading the keychain item gave.
enum KeychainRead: Equatable {
    case found(Data)
    case notFound
    /// macOS would have had to ask the user, because the login keychain is locked or the item was made by a
    /// differently signed build. Rebrab refuses, so this is not an answer about the item.
    case needsAuthentication
    case failed
}

/// The one keychain item, behind the calls the key store makes, so the key store can be tested without a keychain.
protocol KeychainItemAccess: Sendable {
    func read() -> KeychainRead
    /// Adds the item. False when it couldn't be, including when one is there already.
    func add(_ data: Data) -> Bool
    func delete() -> Bool
}

/// The item in the user's login keychain, a generic password under a service named for this module. Every call
/// asks the keychain not to show a dialog.
struct SecurityKeychainAccess: KeychainItemAccess {
    let service: String

    private var query: [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "key",
            kSecUseAuthenticationContext as String: context,
        ]
    }

    func read() -> KeychainRead {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecSuccess: return (result as? Data).map(KeychainRead.found) ?? .failed
        case errSecItemNotFound: return .notFound
        case errSecInteractionNotAllowed, errSecAuthFailed: return .needsAuthentication
        default: return .failed
        }
    }

    func add(_ data: Data) -> Bool {
        var request = query
        request[kSecValueData as String] = data
        return SecItemAdd(request as CFDictionary, nil) == errSecSuccess
    }

    func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// The key the Bluetooth address hashes use: 32 random bytes, made on first use and kept in the keychain. The module
/// asks the keychain not to show a dialog, so if macOS would have to ask, because the login keychain is locked or the
/// item was made by a differently signed build, the key is unavailable and readings stay unknown, rather than a prompt
/// appearing out of context. That case is told apart from a missing key so the editor can say so.
///
/// Whatever the keychain answers is remembered, a failure too, so a locked keychain isn't asked again at every
/// Bluetooth event. It is asked again after ``invalidate()``, which a wake, Refresh Devices and a reset call.
final class BluetoothKeychain: BluetoothKeyStoring, @unchecked Sendable {
    static let live = BluetoothKeychain(
        access: SecurityKeychainAccess(service: "\(Bundle.main.bundleIdentifier ?? "Rebrab Triggers").bluetooth-address-key")
    )

    private let access: any KeychainItemAccess
    private let randomBytes: @Sendable () -> Data?
    private let lock = NSLock()
    private var remembered: (key: Data?, blocked: Bool)?

    init(access: any KeychainItemAccess, randomBytes: @escaping @Sendable () -> Data? = BluetoothKeychain.systemRandomBytes) {
        self.access = access
        self.randomBytes = randomBytes
    }

    static func systemRandomBytes() -> Data? {
        var bytes = Data(count: 32)
        let count = bytes.count
        let status = bytes.withUnsafeMutableBytes { $0.baseAddress.map { SecRandomCopyBytes(kSecRandomDefault, count, $0) } }
        return status == errSecSuccess ? bytes : nil
    }

    /// The key, made if there is none yet. Nil when the keychain can't give or take one without asking.
    func key() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return resolve().key
    }

    var needsAuthentication: Bool {
        lock.lock()
        defer { lock.unlock() }
        return resolve().blocked
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        remembered = nil
    }

    func reset() -> BluetoothKeyReset {
        lock.lock()
        defer { lock.unlock() }
        remembered = nil
        guard access.delete() else { return .couldNotRemove }
        let made = resolve()
        return made.key == nil ? .couldNotCreate : .done
    }

    /// Reads, or makes the key if there is none, and remembers the answer. The lock is held.
    private func resolve() -> (key: Data?, blocked: Bool) {
        if let remembered { return remembered }
        let answer: (key: Data?, blocked: Bool)
        switch access.read() {
        case let .found(data) where data.count >= 16: answer = (data, false)
        case .needsAuthentication: answer = (nil, true)
        case .notFound: answer = (create(), false)
        case .found, .failed: answer = (nil, false)
        }
        remembered = answer
        return answer
    }

    private func create() -> Data? {
        guard let bytes = randomBytes() else { return nil }
        if access.add(bytes) { return bytes }
        // Another copy of the module made it in the meantime.
        if case let .found(data) = access.read(), data.count >= 16 { return data }
        return nil
    }
}
