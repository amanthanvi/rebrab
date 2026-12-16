//
//  WiFiEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI
import TriggersCore

struct WiFiEditor: View {
    @Binding var value: WiFiCondition
    let manager: TriggersManager

    var body: some View {
        Picker("Wi-Fi", selection: $value.kind) {
            Text("Connected to a network").tag(WiFiCondition.Kind.connectedTo)
            Text("Connected to any other network").tag(WiFiCondition.Kind.connectedElsewhere)
            Text("Connected to any Wi-Fi network").tag(WiFiCondition.Kind.anyNetwork)
            Text("Not connected").tag(WiFiCondition.Kind.notConnected)
        }
        .accessibilityLabel("Wi-Fi condition")
        if value.kind.needsNames {
            if value.kind == .connectedElsewhere {
                Text("Run only when macOS reports a network name outside this list.")
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
            }
            ForEach(0 ..< max(1, value.networks.count), id: \.self) { index in
                HStack {
                    TextField("Network name", text: network(at: index))
                        .accessibilityLabel("Wi-Fi network \(index + 1)")
                    if value.networks.count > 1 {
                        Button {
                            guard value.networks.indices.contains(index) else { return }
                            value.networks.remove(at: index)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel("Remove Wi-Fi network \(index + 1)")
                    }
                }
            }
            HStack {
                Button("Add Network") { value.networks.append("") }
                    .disabled(value.networks.isEmpty || value.networks.contains(where: \.isEmpty))
                if case let .connected(ssid?) = manager.environment.wifi, !ssid.isEmpty,
                   !value.networks.contains(where: { $0.utf8.elementsEqual(ssid.utf8) })
                {
                    Button("Add \(ssid)") {
                        if let blank = value.networks.firstIndex(of: "") {
                            value.networks[blank] = ssid
                        } else {
                            value.networks.append(ssid)
                        }
                    }
                    .accessibilityLabel("Add the current network, \(ssid)")
                }
            }
            .buttonStyle(.borderless)
        }
    }

    /// Commas and trailing spaces can be part of an SSID. Store each field verbatim.
    private func network(at index: Int) -> Binding<String> {
        Binding(
            get: { value.networks.indices.contains(index) ? value.networks[index] : "" },
            set: { name in
                if value.networks.indices.contains(index) {
                    value.networks[index] = name
                } else if value.networks.isEmpty, index == 0 {
                    value.networks = [name]
                }
            }
        )
    }
}
