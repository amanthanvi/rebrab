//
//  Condition+SpaceBluetooth.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The desktop a display shows is, or is not, a chosen one. A Space's ID changes at every login, so a desktop is
/// told apart by its display and its number there, as Mission Control counts them: Desktop 3 on the Studio Display.
/// Rearranging the desktops, or adding or removing one before it, changes which one a number means.
public struct SpaceCondition: Codable, Equatable, Sendable {
    public static let desktopRange: ClosedRange<Int> = 1 ... 64

    /// The display's UUID, which survives restarts.
    public var displayID: String
    /// What the display was called when it was chosen, for the title. It plays no part in matching.
    public var displayName: String
    /// The desktop's number on that display, counting desktops only.
    public var desktop: Int
    public var isActive: Bool

    public init(displayID: String = "", displayName: String = "", desktop: Int = 1, isActive: Bool = true) {
        self.displayID = displayID
        self.displayName = displayName
        self.desktop = desktop
        self.isActive = isActive
    }

    /// Nil until Rebrab has reported the Spaces. A display missing from a report that lists others isn't showing
    /// the desktop, so "is" doesn't hold and "is not" does.
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        guard let spaces = environment.spaces, !spaces.displays.isEmpty else { return .unknown }
        let current = spaces.displays.first { $0.id == displayID }?.currentDesktop
        return Truth((current == desktop) == isActive)
    }
}

/// The desktops Rebrab last reported, display by display.
public struct SpacesReading: Equatable, Sendable {
    public struct Display: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        /// The numbers of its desktops, in order.
        public var desktops: [Int]
        /// The number of the desktop it shows now, or nil while it shows a full screen Space.
        public var currentDesktop: Int?

        public init(id: String, name: String, desktops: [Int], currentDesktop: Int?) {
            self.id = id
            self.name = name
            self.desktops = desktops
            self.currentDesktop = currentDesktop
        }
    }

    public var displays: [Display]

    public init(displays: [Display]) {
        self.displays = displays
    }

    /// Every desktop that can be chosen, as a condition for it.
    public var choices: [SpaceCondition] {
        displays.flatMap { display in
            display.desktops.map { SpaceCondition(displayID: display.id, displayName: display.name, desktop: $0) }
        }
    }
}

extension SpaceCondition {
    /// How the editor and the title name the desktop: its number, and the display when there is more than one
    /// or when it isn't the only one that was chosen from.
    public func title(showingDisplay: Bool) -> String {
        if showingDisplay, !displayName.isEmpty {
            return String(localized: "Desktop \(desktop) on \(displayName)")
        }
        return String(localized: "Desktop \(desktop)")
    }

    var summary: String {
        let name = title(showingDisplay: true)
        return isActive ? String(localized: "\(name) is showing") : String(localized: "\(name) is not showing")
    }
}

/// One paired Bluetooth device is, or is not, connected. The device is told apart by a keyed hash of its address, so
/// the trigger file holds no address that another process could read without Bluetooth access. Everything the user
/// sees is the name they chose, and the address itself is never kept, shown or logged.
public struct BluetoothCondition: Codable, Equatable, Sendable {
    /// The HMAC-SHA256 of the normalized address under this Mac's key, in hex. Empty until a device is chosen.
    public var addressHash: String
    /// Which key made the hash. If the key is lost and made again, no stored hash matches any more, and this is
    /// how that is told from a device that is simply not connected.
    public var keyID: String
    public var name: String
    public var isConnected: Bool

    public init(addressHash: String = "", keyID: String = "", name: String = "", isConnected: Bool = true) {
        self.addressHash = addressHash
        self.keyID = keyID
        self.name = name
        self.isConnected = isConnected
    }

    /// An address in any of the usual spellings, such as `AA-BB-CC-DD-EE-FF`, as twelve lowercase hex digits.
    /// Nil for anything that isn't six bytes.
    public static func normalized(address: String) -> String? {
        let digits = address.lowercased().filter { $0.isHexDigit }
        let separators = address.filter { !$0.isHexDigit }.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " }
        return digits.count == 12 && separators ? digits : nil
    }

    /// A hash is 64 lowercase hex digits; a key ID is 16.
    static func isHex(_ text: String, count: Int) -> Bool {
        text.count == count && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    var isValid: Bool {
        Self.isHex(addressHash, count: 64) && Self.isHex(keyID, count: 16) && !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Unknown until Bluetooth access is allowed and the connected devices are read, and while the hash was made by
    /// a key that isn't the one in use. Then the device is either among the connected ones or it isn't.
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        guard environment.permission(.bluetooth).isGranted, let reading = environment.connectedBluetooth,
              reading.keyID == keyID, Self.isHex(addressHash, count: 64)
        else { return .unknown }
        return Truth(reading.hashes.contains(addressHash) == isConnected)
    }

    var summary: String {
        isConnected ? String(localized: "\(name) is connected") : String(localized: "\(name) is not connected")
    }
}
