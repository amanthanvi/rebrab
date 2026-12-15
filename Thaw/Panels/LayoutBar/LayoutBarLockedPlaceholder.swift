//
//  LayoutBarLockedPlaceholder.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

/// What a Layout bar shows in place of a section behind the reveal lock (MB-SEC-056): no items and no
/// drop target, and a button that asks for Touch ID or the password, for its own Layout or preview alone (06#8).
struct LayoutBarLockedPlaceholder: View {
    let section: MenuBarSectionName
    let gate: RevealGate
    /// What Unlock asks for; the Rebrab Bar's preview of Always Hidden shows Hidden too.
    var sections: [MenuBarSectionName]?
    /// The host this placeholder sits in. Without one that is open, Unlock is off: there is nothing to scope its grant to.
    @Environment(\.revealLockPresentationID) private var presentationID

    var body: some View {
        HStack(spacing: ThawSpacing.tight) {
            Image(systemName: "lock.fill")
                .foregroundStyle(ThawInk.supporting)
            Text("\(section.localizedName) is locked")
                .foregroundStyle(ThawInk.supporting)
            Spacer()
            Button("Unlock…") {
                #if DEBUG
                if presentationID == nil { assertionFailure("LayoutBarLockedPlaceholder mounted without revealLockPresentationID") }
                #endif
                Task { await Self.unlock(sections ?? [section], gate: gate, presentationID: presentationID) }
            }
            .buttonStyle(.settingsGlass)
            .disabled(gate.isAsking || !gate.presentations.isOpen(presentationID))
        }
        .padding(.horizontal, ThawSpacing.tight)
        .frame(minHeight: LayoutBarScrollView.barHeight)
        .accessibilityElement(children: .combine)
    }

    /// Unlock for presentationID alone. In the settings process the app's one coordinator asks; here the gate does.
    static func unlock(
        _ wanted: [MenuBarSectionName],
        gate: RevealGate,
        presentationID: UUID?,
        remote: SettingsRemote? = SettingsRemote.current
    ) async {
        if let remote {
            await gate.unlockForPresentation(wanted, presentationID: presentationID) {
                await RevealLockSettingsLink.confirmUnlock(remote: remote)
            }
        } else {
            await gate.unlockForPresentation(wanted, presentationID: presentationID)
        }
    }
}

extension EnvironmentValues {
    /// The Layout or preview host a view sits in, whose own Unlock its reads and edits count (MB-SEC-056, 06#8).
    @Entry var revealLockPresentationID: UUID?
}

/// Makes the view a Layout or Rebrab Bar preview host: its Unlock grants last while it is open, and only its own
/// descendants read them (MB-SEC-056, 06#8). Window controllers register their own instead (`LayoutDashboardWindow`).
struct RevealLockPresentation: ViewModifier {
    let gate: RevealGate
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let host = RevealLockPresentationHost(gate: gate, id: id)
        content
            .environment(\.revealLockPresentationID, id)
            .onAppear { host.open() }
            .onDisappear { host.close() }
    }
}

/// One view host's registration with the gate: opened as it appears and closed as it goes, by `RevealLockPresentation`.
@MainActor
struct RevealLockPresentationHost {
    let gate: RevealGate
    let id: UUID

    func open() {
        gate.presentationOpened(id)
    }

    func close() {
        gate.presentationClosed(id)
    }
}

extension View {
    func revealLockPresentation(_ gate: RevealGate) -> some View {
        modifier(RevealLockPresentation(gate: gate))
    }
}
