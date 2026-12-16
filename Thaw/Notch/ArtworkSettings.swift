//
//  ArtworkSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Both switches and every selected player are local to this Mac. Enabling one never grants the others.
struct ArtworkSettings: View {
    let lookup: ArtworkLookup

    var body: some View {
        DisclosureGroup("Missing album covers") {
            VStack(alignment: .leading, spacing: ThawSpacing.compact) {
                Text("When a selected player has no cover, Rebrab sends the artist and album to MusicBrainz. The Cover Art Archive and Internet Archive receive the album ID. These services see your IP address. MetaBrainz keeps request logs with no stated time limit.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Websites choose the artist and album, even for local files played in a browser. Rebrab sends no song title, player name, account or device ID. Covers stay in memory.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Link("MetaBrainz privacy", destination: URL(string: "https://metabrainz.org/privacy")!)
                    Link("Internet Archive terms", destination: URL(string: "https://archive.org/about/terms.php")!)
                }
                Toggle("Allow network access for Now Playing", isOn: Binding(
                    get: { lookup.network },
                    set: {
                        NotchNetworkAccess.setAllowed($0, for: ArtworkConsent.module, store: lookup.store)
                        lookup.consentChanged()
                    }
                ))
                Toggle("Look up missing album covers online", isOn: Binding(
                    get: { lookup.enabled },
                    set: {
                        lookup.store.set($0, forKey: ArtworkConsent.lookupKey)
                        lookup.consentChanged()
                    }
                ))
                if lookup.enabled {
                    playerMenu
                }
            }
            .font(.callout)
            .padding(.vertical, 4)
        }
    }

    private var playerMenu: some View {
        let builtIn = ArtworkConsent.players
        let extra = lookup.selected.union(lookup.seen).subtracting(builtIn.map(\.id)).sorted()
        return Menu {
            ForEach(builtIn, id: \.id) { player in
                Toggle(isOn: binding(player.id)) { Text(verbatim: player.name) }
            }
            if !extra.isEmpty {
                Divider()
                ForEach(extra, id: \.self) { id in
                    Toggle(isOn: binding(id)) { Text(verbatim: id) }
                }
            }
        } label: {
            if lookup.selected.isEmpty {
                Text("Choose players…")
            } else {
                let names = builtIn.filter { lookup.selected.contains($0.id) }.map(\.name)
                let list = names + extra.filter { lookup.selected.contains($0) }
                Text(verbatim: list.formatted(.list(type: .and)))
                    .lineLimit(2)
            }
        }
        .accessibilityLabel("Players allowed to look up covers")
        .fixedSize(horizontal: false, vertical: true)
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { lookup.selected.contains(id) },
            set: {
                ArtworkConsent.set($0, for: id, in: lookup.store)
                lookup.consentChanged()
            }
        )
    }
}
