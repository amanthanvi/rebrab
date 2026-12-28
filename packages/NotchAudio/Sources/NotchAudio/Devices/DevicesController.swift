//
//  DevicesController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// AirPods, Bluetooth devices and the Mac's battery (S10 plan §9; NS-AUD-008 to 012). Bluetooth is
/// only read, and re-read before every touch: a wake, a callback, a timer tick, an enumeration. If it
/// isn't allowed, everything Bluetooth stops and its banners go. The module asks for it only from its
/// own switches. No device name or address is ever logged.
@MainActor
final class DevicesController {
    /// Each device's connect and low banners have keys of their own, opaque and in memory only:
    /// `device-<n>` and `deviceLow-<n>`, never from a name or an address.
    static let deviceKey = "device"
    static let deviceLowKey = "deviceLow"
    static let macKey = "macBattery"
    static let macLowKey = "macLow"
    /// The bounded re-read, only for a connected device that has shown a level.
    static let rereadInterval: TimeInterval = 60
    static let rereadTolerance: TimeInterval = 10

    let model = DevicesModel()
    private let context: NotchModuleContext
    private let settings: DeviceSettings
    private let bluetooth: BluetoothDeviceSource
    private let batteries: DeviceBatteryReader
    private let power: MacPowerSource
    private let isForeground: @MainActor () -> Bool
    private var connections = DeviceConnections()
    private var alarms = BatteryAlarms()
    private var devices: [DeviceIdentity: ConnectedDevice] = [:]
    /// Devices that have shown a level in the registry; only these are re-read.
    private var withLevels: Set<DeviceIdentity> = []
    private var lastPower: MacPowerState?
    private var rereadTimer: Timer?
    private let retryDelay: Duration
    private(set) var batteryRetries: [DeviceIdentity: Task<Void, Never>] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var watchingBluetooth = false
    private var watchingPower = false
    /// Each device's number, for its banner keys; the keys this launch has published.
    private var numbers: [DeviceIdentity: Int] = [:]
    /// The one request for Bluetooth in flight, from either switch or **Allow…**.
    private(set) var bluetoothRequest: Task<Void, Never>?

    init(
        context: NotchModuleContext,
        settings: DeviceSettings,
        bluetooth: BluetoothDeviceSource,
        batteries: DeviceBatteryReader,
        power: MacPowerSource,
        retryDelay: Duration = .milliseconds(800),
        isForeground: @escaping @MainActor () -> Bool = { NSApplication.shared.isActive }
    ) {
        self.context = context
        self.settings = settings
        self.bluetooth = bluetooth
        self.batteries = batteries
        self.power = power
        self.isForeground = isForeground
        self.retryDelay = retryDelay
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [(workspace, NSWorkspace.didWakeNotification), (NotificationCenter.default, NSApplication.didBecomeActiveNotification)] {
            let isWake = name == NSWorkspace.didWakeNotification
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if isWake { self?.didWake() } else { self?.sync() }
                }
            }
            observers.append((center, token))
        }
        sync()
    }

    func stop() {
        bluetoothRequest?.cancel()
        bluetoothRequest = nil
        model.requestingBluetooth = false
        stopBluetooth()
        power.stop()
        watchingPower = false
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        endBanners([Self.macKey, Self.macLowKey])
        lastPower = nil
    }

    /// Bluetooth may be touched only while it's wanted and allowed, read now, without prompting.
    private var bluetoothAllowed: Bool {
        let status = context.permissionStatus(.bluetooth)
        model.bluetoothStatus = status
        return settings.needsBluetooth && status == .granted
    }

    /// Settings changed, or the app came forward: Bluetooth is re-read, status only.
    func sync() {
        let wasWatching = watchingBluetooth
        if bluetoothAllowed {
            if !watchingBluetooth { startBluetooth() }
        } else if watchingBluetooth {
            // Switched off or revoked: every callback on its way does nothing, and its banners go.
            stopBluetooth()
        }
        endBanners(model.banners.compactMap { settings.wants($1.content) ? nil : $0 })
        for id in batteryRetries.keys where devices[id].map({ !settings.readsBattery(for: $0.kind) }) ?? true {
            batteryRetries.removeValue(forKey: id)?.cancel()
        }
        withLevels = withLevels.filter { id in
            devices[id].map { settings.warnsWhenLow(accessory: $0.kind.isAudioAccessory) } ?? false
        }
        if wasWatching, watchingBluetooth, bluetoothAllowed {
            readBatteries(of: devices.values.lazy.filter { [settings] in settings.warnsWhenLow(accessory: $0.kind.isAudioAccessory) })
        }
        updateRereadTimer()
        if settings.needsPower {
            if !watchingPower {
                power.start { [weak self] in self?.powerChanged() }
                watchingPower = true
            }
            powerChanged()
        } else {
            power.stop()
            watchingPower = false
            lastPower = nil
            endBanners([Self.macKey, Self.macLowKey])
        }
    }

    // MARK: Bluetooth

    /// Each enumeration is preceded by its own status read. The first snapshot is the suppression
    /// baseline; the watcher's own, taken once its callbacks are registered, confirms it. A device
    /// only the second shows banners as a connect, unless the start is at wake (`silently`).
    private func startBluetooth(silently: Bool = false) {
        guard bluetoothAllowed else { return }
        let first = bluetooth.connectedDevices()
        let generation = connections.start(connectedNow: Set(first.map(\.identity)))
        watchingBluetooth = true
        let second = bluetooth.start(
            generation: generation,
            mayTouch: { [weak self] in self?.bluetoothAllowed ?? false },
            lost: { [weak self] in self?.stopBluetooth() },
            onChange: { [weak self] device, isConnected, generation in
                self?.bluetoothChanged(device, connected: isConnected, generation: generation)
            }
        )
        guard watchingBluetooth else { return }
        let arrived = connections.confirm(connectedNow: Set(second.map(\.identity)), silently: silently)
        let seeded = second.filter { !arrived.contains($0.identity) }
        devices = Dictionary(seeded.map { ($0.identity, $0) }) { first, _ in first }
        // Devices seeded silently still have their battery read, so a first reading below warns.
        readBatteries(of: seeded)
        for device in second where arrived.contains(device.identity) {
            bluetoothChanged(device, connected: true, generation: generation)
        }
    }

    private func stopBluetooth() {
        bluetooth.stop()
        connections.stop()
        watchingBluetooth = false
        devices = [:]
        withLevels = []
        for retry in batteryRetries.values { retry.cancel() }
        batteryRetries = [:]
        updateRereadTimer()
        endBanners(model.banners.keys.filter { $0 != Self.macKey && $0 != Self.macLowKey })
    }

    /// At wake the Mac's power is read again whatever the Bluetooth switches say; Bluetooth is
    /// re-read first, then resynced, or started silently if it was allowed while dormant.
    func didWake() {
        if settings.needsPower { powerChanged() }
        let allowed = bluetoothAllowed
        guard watchingBluetooth else {
            if allowed { startBluetooth(silently: true) }
            return
        }
        guard allowed else {
            stopBluetooth()
            return
        }
        for retry in batteryRetries.values { retry.cancel() }
        batteryRetries = [:]
        let connected = bluetooth.resync()
        devices = Dictionary(connected.map { ($0.identity, $0) }) { first, _ in first }
        connections.retake(connectedNow: Set(devices.keys))
        withLevels.formIntersection(devices.keys)
        readBatteries(of: connected)
        updateRereadTimer()
    }

    func bluetoothChanged(_ device: ConnectedDevice, connected isConnected: Bool, generation: Int) {
        guard generation == connections.generation else { return }
        guard bluetoothAllowed else {
            stopBluetooth()
            return
        }
        let change = isConnected ? connections.didConnect(device.identity, generation: generation)
            : connections.didDisconnect(device.identity, generation: generation)
        guard let change else { return }
        switch change {
        case .connected:
            devices[device.identity] = device
            let levels = readBattery(of: device, using: batteries.levels(of:))
            if levels == nil, settings.readsBattery(for: device.kind) { retryBattery(of: device) }
            if settings.showsConnection(for: device.kind) {
                show(key(Self.deviceKey, for: device.identity), .connected(name: device.name, kind: device.kind, levels: levels), seconds: seconds(for: device.kind))
            }
        case .disconnected:
            // SDP records can disappear at disconnect. The last connected identity owns this alert.
            let device = devices.removeValue(forKey: device.identity) ?? device
            batteryRetries.removeValue(forKey: device.identity)?.cancel()
            withLevels.remove(device.identity)
            updateRereadTimer()
            if numbers[device.identity] != nil {
                endBanners([key(Self.deviceLowKey, for: device.identity), key(Self.deviceKey, for: device.identity)])
            }
            if settings.showsDisconnect(for: device.kind) {
                show(key(Self.deviceKey, for: device.identity), .disconnected(name: device.name, kind: device.kind), seconds: seconds(for: device.kind))
            }
        }
        context.log(.info, isConnected ? "a Bluetooth device connected" : "a Bluetooth device disconnected")
    }
}

// MARK: Requests, banners and batteries

extension DevicesController {
    /// Asks for Bluetooth, once at a time, from either switch or **Allow…**. The task rechecks that
    /// Rebrab is in the foreground and macOS still hasn't been asked; when it ends, with an answer or
    /// a timeout, the status is read again and **Allow…** comes back if it's still unasked.
    func requestBluetooth() {
        guard bluetoothRequest == nil else { return }
        model.requestingBluetooth = true
        let context = context, isForeground = isForeground
        bluetoothRequest = Task { [weak self] in
            if !Task.isCancelled, self?.settings.needsBluetooth == true, isForeground(), context.permissionStatus(.bluetooth) == .notAsked {
                _ = await context.requestPermission(.bluetooth)
            }
            guard !Task.isCancelled, let self else { return }
            bluetoothRequest = nil
            model.requestingBluetooth = false
            sync()
        }
    }

    /// Ends these banners and clears their entries.
    private func endBanners(_ keys: some Sequence<String>) {
        for key in keys {
            context.end(key: key)
            model.banners[key] = nil
        }
    }

    private func key(_ base: String, for device: DeviceIdentity) -> String {
        let number = numbers[device] ?? (numbers.count + 1)
        numbers[device] = number
        return "\(base)-\(number)"
    }

    private func seconds(for kind: DeviceKind) -> TimeInterval {
        kind.isAudioAccessory ? settings.airPodsSeconds : settings.deviceSeconds
    }

    /// A registry entry can appear just after the connect notice. Give it one more chance,
    /// updating the first banner in place without extending its lifetime.
    private func retryBattery(of device: ConnectedDevice) {
        let id = device.identity
        batteryRetries[id] = Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            guard !Task.isCancelled, let self else { return }
            batteryRetries[id] = nil
            guard bluetoothAllowed else { stopBluetooth(); return }
            guard devices[id] == device, let levels = readBattery(of: device, using: batteries.levels(of:)) else { return }
            let key = key(Self.deviceKey, for: id)
            guard case .connected = model.banners[key]?.content else { return }
            model.banners[key]?.content = .connected(name: device.name, kind: device.kind, levels: levels)
        }
    }

    private func readBatteries(of devices: some Sequence<ConnectedDevice>) {
        batteries.withSnapshot { lookup in
            for device in devices { readBattery(of: device, using: lookup, alertsOnly: true) }
        }
    }

    /// Reads levels for an enabled device, checking each component's alarm. Every
    /// component low in this reading goes in one banner for the device.
    @discardableResult
    private func readBattery(of device: ConnectedDevice, using lookup: DeviceBatteryLookup, alertsOnly: Bool = false) -> DeviceBatteryLevels? {
        let accessory = device.kind.isAudioAccessory
        guard settings.readsBattery(for: device.kind), bluetoothAllowed else { return nil }
        // Only a connection banner uses the level when low battery alerts are off.
        let warns = settings.warnsWhenLow(accessory: accessory)
        guard !alertsOnly || warns, let levels = lookup(device.identity), !levels.isEmpty else { return nil }
        guard warns else { return levels }
        let threshold = accessory ? settings.airPodsThreshold : settings.deviceThreshold
        withLevels.insert(device.identity)
        updateRereadTimer()
        let id = device.identity
        let components: [(BatteryComponent, Int?, String?)] = [
            (.left(id), levels.left, String(localized: "Left")),
            (.right(id), levels.right, String(localized: "Right")),
            (.batteryCase(id), levels.batteryCase, String(localized: "Case")),
            (.single(id), levels.single, nil),
        ]
        var low: [DeviceBanner.Low] = []
        for (component, level, label) in components where alarms.reading(level, of: component, threshold: threshold) {
            low.append(DeviceBanner.Low(component: label, level: level ?? 0))
        }
        if !low.isEmpty {
            let name = device.name ?? device.kind.fallbackName
            show(key(Self.deviceLowKey, for: device.identity), .deviceLow(name: name, components: low, isAccessory: accessory), seconds: settings.lowBatterySeconds)
        }
        return levels
    }

    private func updateRereadTimer() {
        let wanted = watchingBluetooth && !withLevels.isEmpty
        if wanted, rereadTimer == nil {
            let timer = Timer(timeInterval: Self.rereadInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reread() }
            }
            timer.tolerance = Self.rereadTolerance
            RunLoop.main.add(timer, forMode: .common)
            rereadTimer = timer
        } else if !wanted, let timer = rereadTimer {
            timer.invalidate()
            rereadTimer = nil
        }
    }

    var isRereading: Bool {
        rereadTimer != nil
    }

    func reread() {
        guard bluetoothAllowed else {
            stopBluetooth()
            return
        }
        readBatteries(of: withLevels.lazy.compactMap { self.devices[$0] })
    }

    // MARK: The Mac's battery

    func powerChanged() {
        guard settings.needsPower, let state = power.read() else { return }
        defer { lastPower = state }
        if state.isPluggedIn, model.banners[Self.macLowKey] != nil {
            endBanners([Self.macLowKey])
        }
        if settings.macLow, alarms.reading(state.isPluggedIn ? nil : state.level, of: .mac, threshold: settings.macThreshold) {
            show(Self.macLowKey, .macLow(level: state.level), seconds: settings.lowBatterySeconds)
        }
        guard let last = lastPower else { return }
        guard state.isPluggedIn else {
            if last.isPluggedIn { endBanners([Self.macKey]) }
            return
        }
        // Only an observed charge to full re-arms the alarm. An Optimized Charging pause is not full.
        if state.charged == .full, last.isCharging { alarms.chargeCycleCompleted(.mac) }
        if state.charged == .full, last.charged == nil, settings.macCharged {
            show(Self.macKey, .charged, seconds: settings.macSeconds)
        } else if state.isCharging, !last.isCharging, settings.macCharging {
            show(Self.macKey, .charging(level: state.level), seconds: settings.macSeconds)
        } else if !last.isPluggedIn, settings.macCharging {
            show(Self.macKey, .pluggedIn(level: state.level), seconds: settings.macSeconds)
        }
    }

    // MARK: Banners

    private func show(_ key: String, _ content: DeviceBanner.Content, seconds: TimeInterval) {
        model.banners[key] = DeviceBanner(content: content)
        let now = context.now
        let low = key.hasPrefix(Self.deviceLowKey) || key == Self.macLowKey
        // Low battery is critical, so it shows through Quiet the notch (S10 plan §9).
        context.publish(Activity(
            id: context.activityID(key),
            priority: low ? 10 : 0,
            interruption: low ? .critical : .active,
            lanes: [.overlay],
            createdAt: now,
            expiresAt: now.addingTimeInterval(seconds)
        ))
    }
}
