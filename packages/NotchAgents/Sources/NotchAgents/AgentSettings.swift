//
//  AgentSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import NotchCoreUI
import SwiftUI
import UniformTypeIdentifiers

struct AgentSettings: View {
    let host: AgentsHost?
    let defaults: NotchDefaults
    let module: AgentsModule?
    let marker: NotchCallMarker

    @State private var managing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if module?.listenerFailed == true {
                Text("Rebrab couldn’t open its private connection. Check for another copy, then turn Agents off and on.")
                    .foregroundStyle(.orange)
            }
            if let host, host.owner != nil {
                if module == nil {
                    Text("Turning Agents off stops monitoring. Installed hooks still run until you remove them.")
                        .font(.caption)
                }
                if module != nil || managing || Agent.allCases.contains(where: { defaults.bool(forKey: $0.installedKey) }) {
                    panels(host)
                } else {
                    Button("Manage agent hooks…") { managing = true }
                }
            } else if module != nil {
                Text("Hook setup is available in the running Rebrab app.")
            }
            if let module {
                AgentNoticeSetting(notice: .attention, defaults: defaults, module: module)
                AgentNoticeSetting(notice: .finished, defaults: defaults, module: module)
            }
        }
    }

    private func panels(_ host: AgentsHost) -> some View {
        ForEach(Agent.allCases, id: \.rawValue) { agent in
            AgentHookPanel(agent: agent, host: host, defaults: defaults, module: module, marker: marker)
            Divider()
        }
    }
}

private struct AgentNoticeSetting: View {
    let notice: AgentSessions.Notice
    let defaults: NotchDefaults
    let module: AgentsModule
    @State private var enabled = false
    @State private var seconds: TimeInterval = 15

    var body: some View {
        HStack {
            Toggle(isOn: $enabled) {
                if notice == .attention {
                    Text("Show a banner when an agent needs you")
                } else {
                    Text("Show a banner when a turn ends")
                }
            }
            .onChange(of: enabled) {
                defaults.set(enabled, forKey: notice.key)
                if !enabled { module.disableBanner(notice) }
            }
            if enabled {
                Picker("Banner duration", selection: $seconds) {
                    ForEach(NotchBannerDuration.agentChoices, id: \.self) { value in
                        Text(NotchBannerDuration.label(value)).tag(value)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: seconds) { defaults.set(seconds, forKey: notice.durationKey) }
            }
        }
        .onAppear {
            enabled = defaults.bool(forKey: notice.key, default: notice == .attention)
            seconds = NotchBannerDuration.valid(defaults.object(forKey: notice.durationKey), fallback: 15, among: NotchBannerDuration.agentChoices)
        }
    }
}

private struct AgentHookPanel: View {
    let agent: Agent
    let host: AgentsHost
    let defaults: NotchDefaults
    let module: AgentsModule?
    let marker: NotchCallMarker
    @State private var folder: URL?
    @State private var reporting = true
    @State private var installed = false
    @State private var working = false
    @State private var choosing = false
    @State private var busy = false
    @State private var change: HookChange?
    @State private var problem: HookProblem?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(agent.name, systemImage: agent.symbol).font(.headline)
                Spacer()
                Button("Choose folder…") { choosing = true }
                Button {
                    review()
                } label: {
                    if installed { Text("Remove hooks…") } else { Text("Review hooks…") }
                }
                .disabled(folder == nil)
            }
            if let folder {
                Text(verbatim: folder.appending(path: agent == .codex ? "hooks.json" : "settings.json").path)
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            } else if host.owner == .development {
                Text("In a development build, choose a separate configuration folder.").font(.caption)
            }
            if let problem {
                Text(problem.message).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
            options
        }
        .disabled(busy)
        .onAppear(perform: load)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard let url = try? result.get() else { return }
            do {
                let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                // A recovery attempt should never erase the saved installation location.
                if !installed { defaults.set(data, forKey: agent.bookmarkKey) }
                folder = url
                problem = nil
            } catch {
                problem = .unsafeTarget
            }
        }
        .sheet(item: $change) { preview in
            HookPreview(change: preview, cancel: { change = nil }, confirm: { apply(preview) })
        }
    }

    @ViewBuilder private var options: some View {
        if installed || module?.signals[agent] != nil {
            Toggle("Show sessions in the notch", isOn: $reporting)
                .onChange(of: reporting) {
                    defaults.set(reporting, forKey: agent.enabledKey)
                    if !reporting { module?.reset(agent) }
                }
            if let date = module?.signals[agent] {
                Text("Last signal \(date.formatted())").font(.caption)
            } else if module != nil, reporting {
                Text(agent.waiting).font(.caption)
            }
        }
        if agent == .codex, !installed {
            Toggle("Show when Codex is working", isOn: $working)
            Text("Adds one login shell per model request. Otherwise Codex reports permission requests and completed or interrupted turns.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func load() {
        let bookmark = defaults.data(forKey: agent.bookmarkKey)
        if host.owner == .release || bookmark != nil {
            folder = try? host.folder(for: agent, bookmark: bookmark)
            if folder == nil { problem = .unsafeTarget }
        }
        installed = defaults.bool(forKey: agent.installedKey)
        reporting = defaults.bool(forKey: agent.enabledKey, default: true)
    }

    private func review() {
        guard let folder else { return }
        busy = true
        let removal = installed
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let installer = try host.installer(for: agent, folder: folder, working: working)
                let result = try await Task.detached(priority: .userInitiated) { [marker] in
                    try marker.around { try installer.preview(expectingRemoval: removal) }
                }.value
                guard !Task.isCancelled, self.folder == folder else { return }
                change = result
            } catch {
                problem = error as? HookProblem ?? .unsafeTarget
            }
        }
    }

    private func apply(_ preview: HookChange) {
        guard let folder, change?.id == preview.id else { return }
        change = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let installer = try host.installer(for: agent, folder: folder, working: working)
                preview.rememberFolder(in: defaults)
                try await Task.detached(priority: .userInitiated) { [marker] in
                    try marker.around { try installer.commit(preview) }
                }.value
                installed = !preview.removing
                preview.recordSuccess(in: defaults)
                module?.reset(agent)
            } catch {
                problem = error as? HookProblem ?? .write
            }
        }
    }
}
