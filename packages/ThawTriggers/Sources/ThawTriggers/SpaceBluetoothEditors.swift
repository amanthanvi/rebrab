//
//  SpaceBluetoothEditors.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import TriggersCore

private struct Note: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
    }
}

extension EnvironmentValues {
    /// Where the editor lists Bluetooth devices from. Nil until the module's window supplies the live source, and
    /// the editor then uses an inert one that sees no devices.
    @Entry var bluetoothSource: BluetoothSource?
}

/// The settings of the desktop (Space) condition.
struct SpaceEditor: View {
    @Binding var value: SpaceCondition
    let spaces: SpacesReading?

    /// A desktop is chosen by its display and number together.
    private struct Pick: Hashable {
        var displayID: String
        var desktop: Int
    }

    private var choices: [SpaceCondition] {
        var choices = spaces?.choices ?? []
        // A choice the report doesn't list now, such as a desktop that was closed, stays visible and selected.
        if !value.displayID.isEmpty, !choices.contains(where: { $0.displayID == value.displayID && $0.desktop == value.desktop }) {
            choices.append(value)
        }
        return choices
    }

    private var showsDisplay: Bool {
        (spaces?.displays.count ?? 0) > 1 || (!value.displayID.isEmpty && spaces?.displays.contains { $0.id == value.displayID } == false)
    }

    private func displayName(of pick: Pick) -> String {
        choices.first { $0.displayID == pick.displayID }?.displayName ?? ""
    }

    private var selection: Binding<Pick?> {
        Binding(
            get: { value.displayID.isEmpty ? nil : Pick(displayID: value.displayID, desktop: value.desktop) },
            set: { pick in
                guard let pick, let choice = choices.first(where: { $0.displayID == pick.displayID && $0.desktop == pick.desktop }) else { return }
                value.displayID = choice.displayID
                value.displayName = choice.displayName
                value.desktop = choice.desktop
            }
        )
    }

    var body: some View {
        Picker("Desktop", selection: selection) {
            if value.displayID.isEmpty {
                Text("Choose a desktop").tag(Pick?.none)
            }
            ForEach(choices.map { Pick(displayID: $0.displayID, desktop: $0.desktop) }, id: \.self) { pick in
                let choice = SpaceCondition(displayID: pick.displayID, displayName: displayName(of: pick), desktop: pick.desktop)
                Text(choice.title(showingDisplay: showsDisplay)).tag(Pick?.some(pick))
            }
        }
        .accessibilityLabel("Desktop to watch")
        Picker("The display", selection: $value.isActive) {
            Text("Is showing it").tag(true)
            Text("Is not showing it").tag(false)
        }
        .accessibilityLabel("Whether the display shows the desktop")
        if spaces == nil {
            Note("Waiting for Rebrab to report the desktops.")
        }
        Note("A desktop is found by its number on its display, as Mission Control counts them, so the trigger still works after a restart or a new login. Adding, removing or moving desktops changes which one a number means. Full screen apps can't be chosen.")
        Note("With \"Displays have separate Spaces\" off, desktops are recorded against the main display. If a display isn't connected, as when you undock or close the lid, it isn't showing the desktop, so \"Is not showing it\" holds.")
    }
}

extension View {
    /// Calls `action` when the module comes to the front or one of its windows becomes key: what follows answering
    /// a macOS prompt, changing a setting in System Settings or connecting a device, none of which tell an open editor.
    func onReturnToModule(perform action: @escaping @MainActor () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in action() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in action() }
    }
}

/// What the Bluetooth editor lists, read from the source together with the access it was read under.
///
/// The list follows the source's own access, not the engine's copy of it: the engine hears of a grant only while it
/// runs and a trigger needs Bluetooth, and a grant made in System Settings tells nobody. So the editor asks for a
/// read again after the prompt is answered and whenever the module comes back to the front, and a read happens only
/// when access has changed since the last one, so neither the devices nor the keychain are asked at every return.
@MainActor
@Observable
final class BluetoothDeviceList {
    private(set) var devices: [HashedBluetoothDevice] = []
    /// The key hashes are made with now. Read when the devices are, so a keychain that can't answer isn't asked at every redraw.
    private(set) var keyID: String?
    /// The key is in the keychain but macOS would have to ask before it could be read.
    private(set) var keyBlocked = false
    /// The access the list was last read under, nil before the first read.
    private(set) var readUnder: PermissionState?

    /// Reads the devices and the key. Before access is granted the keychain isn't touched, so opening the editor
    /// can't make the key. With `askingKeychainAgain` the keychain is asked afresh, as after it was unlocked.
    func reload(from source: BluetoothSource, askingKeychainAgain: Bool = false) {
        if askingKeychainAgain {
            source.refreshKey()
        }
        let access = source.permission
        readUnder = access
        devices = source.pairedDevices()
        keyID = access.isGranted ? source.keyID : nil
        keyBlocked = access.isGranted && keyID == nil && source.keyNeedsAuthentication
    }

    /// Reads again if access changed since the last read, as when it was just granted or taken away. Returns whether it read.
    @discardableResult
    func reloadIfAccessChanged(from source: BluetoothSource) -> Bool {
        guard source.permission != readUnder else { return false }
        reload(from: source)
        return true
    }
}

/// The settings of the Bluetooth device condition.
struct BluetoothEditor: View {
    @Binding var value: BluetoothCondition
    let manager: TriggersManager
    @Environment(\.bluetoothSource) private var injectedSource
    @State private var list = BluetoothDeviceList()
    @State private var isConfirmingReset = false
    @State private var resetResult: BluetoothKeyReset?

    private var source: BluetoothSource {
        injectedSource ?? .inert
    }

    /// Access as the list was last read under, which a grant in System Settings reaches before the engine hears of
    /// it; the engine's reading until the first read.
    private var permission: PermissionState {
        list.readUnder ?? engineAccess
    }

    /// Read from the environment the editor observes, so a grant the engine hears of redraws it.
    private var engineAccess: PermissionState {
        manager.environment.permission(.bluetooth)
    }

    private var devices: [HashedBluetoothDevice] {
        list.devices
    }

    private var keyID: String? {
        list.keyID
    }

    private var keyBlocked: Bool {
        list.keyBlocked
    }

    /// The saved device was hashed by a key that has since been replaced, so it can no longer be matched.
    private var isStale: Bool {
        !value.addressHash.isEmpty && keyID != nil && keyID != value.keyID
    }

    private var choices: [HashedBluetoothDevice] {
        let saved = HashedBluetoothDevice(addressHash: value.addressHash, keyID: value.keyID, name: value.name)
        let chosen = value.addressHash.isEmpty || isStale ? [] : [saved]
        return devices + chosen.filter { chosen in !devices.contains { $0.addressHash == chosen.addressHash } }
    }

    private var hasChoice: Bool {
        !value.addressHash.isEmpty && !isStale
    }

    private func reload(askingKeychainAgain: Bool = false) {
        list.reload(from: source, askingKeychainAgain: askingKeychainAgain)
    }

    /// Back from the prompt or System Settings: a request macOS has since answered is settled, then the list is read
    /// again if access changed.
    private func recheckAccess() {
        source.refresh()
        list.reloadIfAccessChanged(from: source)
    }

    /// Asks macOS through the manager, as saving a trigger would, and joins that request so the list is read the
    /// moment it is answered, whether or not the engine is running to report it.
    private func requestAccess() {
        manager.requestPermission(.bluetooth)
        // An editor closed before the answer arrives reads nothing.
        source.requestAccess { [weak list, source] in list?.reloadIfAccessChanged(from: source) }
    }

    var body: some View {
        Picker("Bluetooth device", selection: Binding(
            get: { hasChoice ? value.addressHash : "" },
            set: { hash in
                if let device = choices.first(where: { $0.addressHash == hash }) {
                    value.addressHash = device.addressHash
                    value.keyID = device.keyID
                    value.name = device.name
                }
            }
        )) {
            if !hasChoice {
                Text("Choose a device").tag("")
            }
            ForEach(choices, id: \.addressHash) { device in
                Text(device.name).tag(device.addressHash)
            }
        }
        .accessibilityLabel("Bluetooth device")
        .confirmationDialog("Reset the Bluetooth key?", isPresented: $isConfirmingReset) {
            Button("Reset Key", role: .destructive) {
                resetResult = source.resetKey()
                reload()
            }
        } message: {
            Text("Rebrab makes a new key. Every saved Bluetooth trigger then asks you to choose its device again.")
        }
        .disabled(!permission.isGranted && !hasChoice)
        .onAppear { reload() }
        .onChange(of: engineAccess) { list.reloadIfAccessChanged(from: source) }
        .onReturnToModule(perform: recheckAccess)
        Picker("The device", selection: $value.isConnected) {
            Text("Is connected").tag(true)
            Text("Is not connected").tag(false)
        }
        .accessibilityLabel("Whether the device is connected")
        if isStale {
            Text("Choose the device again. Rebrab's key for recognising devices was made again, so \(value.name) can't be matched until it is chosen.")
                .font(ThawType.caption)
                .foregroundStyle(.orange)
        }
        if permission == .notDetermined {
            ControlRow(title: "Bluetooth access") {
                Button("Allow Bluetooth Access", action: requestAccess)
                    .accessibilityLabel("Ask macOS to let Rebrab see paired Bluetooth devices")
            }
            Note("Without access Rebrab can't list your devices or tell whether one is connected, so this reads Can't tell yet. macOS asks when you press the button, when you save the trigger while triggers are switched on, or when you switch them on.")
        } else if permission.isGranted {
            if keyBlocked {
                Text("Rebrab can't read its key because macOS would have to ask, and Rebrab doesn't let it. Either your login keychain is locked, or Rebrab was re-signed since it made the key. Unlock your login keychain and press Refresh Devices first. Only if that doesn't help, reset the key, which makes saved Bluetooth triggers ask you to choose their device again.")
                    .font(ThawType.caption)
                    .foregroundStyle(.orange)
                Button("Reset Bluetooth Key", role: .destructive) { isConfirmingReset = true }
                    .accessibilityLabel("Delete Rebrab's key for recognising Bluetooth devices and make a new one")
            } else if keyID == nil {
                Text("Rebrab can't read its key from your keychain, so devices can't be listed.")
                    .font(ThawType.caption)
                    .foregroundStyle(.orange)
            }
            switch resetResult {
            case .couldNotRemove:
                Text("The old key couldn't be removed without macOS asking. Unlock your login keychain and press Refresh Devices, or remove the item for Rebrab's Triggers module in Keychain Access, then try again.")
                    .font(ThawType.caption)
                    .foregroundStyle(.orange)
            case .couldNotCreate:
                Text("The old key was removed, but a new one couldn't be made yet. Press Refresh Devices to try again.")
                    .font(ThawType.caption)
                    .foregroundStyle(.orange)
            case .done, nil:
                EmptyView()
            }
            Button("Refresh Devices") {
                resetResult = nil
                reload(askingKeychainAgain: true)
            }
                .accessibilityLabel("Refresh the list of paired Bluetooth devices")
        }
        Note("The device is told apart by a keyed hash of its Bluetooth address. The key stays in your keychain and the trigger holds only the hash, so no other app can read the address from it. Rebrab never shows or logs the address. Only the name you chose appears.")
    }
}
