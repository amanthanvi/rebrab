//
//  SystemReadings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Where the engine gets the system's readings: the real system in the app, a stand-in in tests.
@MainActor
protocol ReadingsProviding: AnyObject {
    func read(needs: SourceNeeds, now: Date) -> SourceReadings
    /// Stops anything in flight and forgets the counters, as when nothing needs reading.
    func stop()
}

/// Reads the system for the sources widgets use, only the ones a widget needs.
@MainActor
final class SystemReadings: ReadingsProviding {
    private let cpuSource = CPUSource()
    private let wifiSource = WiFiSource()
    private var previousCPU: ReadingMath.CPUTicks?
    private var lastCPU: Double?
    private let readGraphics: @Sendable () -> Double?
    private var graphics: Double?
    private var gpuTask: Task<Void, Never>?
    private var previousNetwork: (counters: [String: ReadingMath.InterfaceCounters], time: Date)?
    private var lastNetwork: (download: Double, upload: Double)?
    private var audioOutput: StatusIconAudioOutput?
    private var audioTask: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, readGraphics: @escaping @Sendable () -> Double? = GPUSource.read) {
        self.defaults = defaults
        self.readGraphics = readGraphics
    }

    func read(needs: SourceNeeds, now: Date) -> SourceReadings {
        var readings = SourceReadings()
        // A reading no widget needs forgets its last sample, so it doesn't average across the gap later.
        if needs.contains(.cpu) {
            readings.cpu = cpuUsage()
        } else {
            previousCPU = nil
            lastCPU = nil
        }
        readings.gpu = gpuUsage(needed: needs.contains(.gpu))
        if needs.contains(.memory) { readings.memory = Self.memoryUsed() }
        if needs.contains(.network) {
            let rate = networkRate(now: now)
            readings.networkDownload = rate?.download
            readings.networkUpload = rate?.upload
        } else {
            previousNetwork = nil
            lastNetwork = nil
        }
        if needs.contains(.battery) {
            let battery = BatteryLevelSource.reading()
            if battery.hasBattery {
                readings.batteryLevel = battery.level
                readings.isCharging = battery.isCharging
            }
        }
        if needs.contains(.wifi) {
            readings.wifiIsOn = DebugOverrides.wifiPower(defaults) ?? wifiSource.isPoweredOn()
            readings.wifiStrength = wifiSource.rssi().map { (Double($0 + 100) / 70).clampedToUnit }
        }
        if needs.contains(.audio) {
            refreshAudio()
            readings.audioOutputName = audioOutput?.name
            readings.audioIsBluetooth = audioOutput?.isBluetooth
        } else {
            audioTask?.cancel()
            audioTask = nil
            audioOutput = nil
        }
        return readings
    }

    /// Whether an audio read is in flight, for tests.
    var isReadingAudio: Bool { audioTask != nil }
    var isReadingGPU: Bool { gpuTask != nil }

    func stop() {
        audioTask?.cancel()
        audioTask = nil
        // A counter read after a long gap would be averaged over the gap, and an old value isn't news.
        previousCPU = nil
        previousNetwork = nil
        lastCPU = nil
        lastNetwork = nil
        _ = gpuUsage(needed: false)
        audioOutput = nil
    }

    /// The driver may take time to answer. One read serves every widget on the next beat.
    private func gpuUsage(needed: Bool) -> Double? {
        guard needed else {
            gpuTask?.cancel()
            gpuTask = nil
            graphics = nil
            return nil
        }
        if gpuTask == nil {
            gpuTask = Task { [weak self, readGraphics] in
                guard !Task.isCancelled else { return }
                let read = Task.detached(priority: .utility) { readGraphics() }
                let value = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
                guard !Task.isCancelled, let self else { return }
                graphics = value
                gpuTask = nil
            }
        }
        return graphics
    }

    private func cpuUsage() -> Double? {
        guard let snapshot = try? cpuSource.readTicks() else { return lastCPU }
        let user = snapshot.cores.reduce(0) { $0 + $1.user }
        let system = snapshot.cores.reduce(0) { $0 + $1.system }
        let idle = snapshot.cores.reduce(0) { $0 + $1.idle }
        let current = ReadingMath.CPUTicks(busy: user + system, total: user + system + idle)
        defer { previousCPU = current }
        guard let previous = previousCPU, let usage = ReadingMath.cpuUsage(from: previous, to: current) else { return lastCPU }
        lastCPU = usage
        return usage
    }

    private func networkRate(now: Date) -> (download: Double, upload: Double)? {
        let current = Self.interfaceCounters()
        defer { previousNetwork = (current, now) }
        guard let previous = previousNetwork,
              let rate = ReadingMath.networkRate(from: previous.counters, to: current, seconds: now.timeIntervalSince(previous.time))
        else { return lastNetwork }
        lastNetwork = rate
        return rate
    }

    /// A sleeping Bluetooth device can make CoreAudio slow to answer, so it is read off the main actor.
    private func refreshAudio() {
        guard audioTask == nil else { return }
        audioTask = Task { [weak self] in
            let read = Task.detached { AudioOutputSource.defaultOutput() }
            let output = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled, let self else { return }
            audioOutput = output
            audioTask = nil
        }
    }

    /// Byte counters of the Ethernet and Wi-Fi style interfaces (en0, en1 and so on).
    nonisolated static func interfaceCounters() -> [String: ReadingMath.InterfaceCounters] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [:] }
        defer { freeifaddrs(list) }
        var counters: [String: ReadingMath.InterfaceCounters] = [:]
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = interface.ifa_data, interface.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            counters[name] = ReadingMath.InterfaceCounters(received: stats.ifi_ibytes, sent: stats.ifi_obytes)
        }
        return counters
    }

    nonisolated static func memoryUsed() -> Double? {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return ReadingMath.memoryUsed(
            internalPages: UInt64(statistics.internal_page_count),
            purgeablePages: UInt64(statistics.purgeable_count),
            wiredPages: UInt64(statistics.wire_count),
            compressedPages: UInt64(statistics.compressor_page_count),
            pageSize: UInt64(sysconf(_SC_PAGESIZE)),
            physicalMemory: ProcessInfo.processInfo.physicalMemory
        )
    }
}

private extension Double {
    var clampedToUnit: Double {
        isFinite ? min(max(self, 0), 1) : 0
    }
}

/// A Debug build can stand in for a reading that would otherwise need the Mac changed: Wi-Fi power,
/// which the agents sharing this Mac need left on. Release builds read the real thing.
enum DebugOverrides {
    static let wifiPowerKey = "RebrabWidgetsDebugWiFi"

    /// "on" or "off" under the key in Debug builds; nil to read the real interface.
    static func wifiPower(_ defaults: UserDefaults) -> Bool? {
        #if DEBUG
            switch defaults.string(forKey: wifiPowerKey)?.lowercased() {
            case "on": true
            case "off": false
            default: nil
            }
        #else
            nil
        #endif
    }
}
