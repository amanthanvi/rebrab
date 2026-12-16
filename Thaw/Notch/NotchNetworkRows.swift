//
//  NotchNetworkRows.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI
import ThawUI

/// One switch per notch module that calls a server, in Privacy › Network access. Each is
/// off until the user turns it on, and names the hosts. Nothing shows while no module
/// declares a host.
struct NotchNetworkRows: View {
    @State private var allowed = Set<ModuleID>()
    @State private var stopObservation: (() -> Void)?

    /// The hosts come from the module types, so nothing is made, in either process.
    private var modules: [(entry: NotchModuleEntry, hosts: [String])] {
        NotchModuleRegistry.offered.compactMap { entry in
            let hosts = entry.type.networkHosts
            return hosts.isEmpty ? nil : (entry, hosts)
        }
    }

    var body: some View {
        ForEach(modules, id: \.entry.id) { module in
            Toggle(isOn: binding(for: module.entry.id)) {
                Text(module.entry.name)
            }
            .settingsSearchAnchor("privacy.notchNetwork.\(module.entry.id.rawValue)")
            .annotation(Self.explanation(for: module.entry.id, hosts: module.hosts))
        }
        .onAppear {
            reload()
            stopObservation?()
            stopObservation = NotchNetworkAccess.observe { reload() }
        }
        .onDisappear {
            stopObservation?()
            stopObservation = nil
        }
    }

    static func explanation(for id: ModuleID, hosts: [String]) -> LocalizedStringResource {
        if id == ArtworkConsent.module {
            return "Only for players you select in Notch settings. Looks up missing covers on MusicBrainz, the Cover Art Archive and the Internet Archive."
        }
        return "Lets the notch module reach \(hosts.formatted(.list(type: .and)))."
    }

    private func reload() {
        allowed = Set(NotchModuleRegistry.offered.map(\.id).filter { NotchNetworkAccess.isAllowed($0) })
    }

    private func binding(for id: ModuleID) -> Binding<Bool> {
        Binding(
            get: { allowed.contains(id) },
            set: { isOn in
                NotchNetworkAccess.setAllowed(isOn, for: id)
                if isOn {
                    allowed.insert(id)
                } else {
                    allowed.remove(id)
                }
            }
        )
    }
}
