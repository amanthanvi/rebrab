//
//  UpdateWindow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import UniformTypeIdentifiers

extension UpdateCenter: NSWindowDelegate {
    /// A separate window keeps a manual check and its save sheet alive outside Settings.
    func show(checkNow: Bool, reporting: Bool = false) {
        guard !stopped else { return }
        if reporting { offersIssueLink = true }
        watch()
        if window == nil {
            let controller = NSHostingController(rootView: UpdateView(center: self))
            let panel = NSWindow(contentViewController: controller)
            panel.isReleasedWhenClosed = false
            panel.title = String(localized: "Software Update")
            panel.delegate = self
            panel.setContentSize(NSSize(width: 540, height: 435))
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if checkNow { check() }
    }

    func windowWillClose(_: Notification) {
        cancel()
        window = nil
        offersIssueLink = false
    }

    func chooseDestination(for release: UpdateRelease) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = release.fileName
        panel.allowedContentTypes = [.diskImage]
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choose a new file for the verified disk image. Existing files will be kept.")
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard let self, let window, self.window === window, response == .OK, let url = panel.url else { return }
            download(release, to: url)
        }
    }
}

struct UpdateView: View {
    let center: UpdateCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "arrow.down.circle")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Rebrab \(center.installed)").font(.title2.bold())
                    if let checked = center.lastCheck {
                        Text("Last check attempted \(checked.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("Update channel", selection: Binding(get: { center.channel }, set: center.select)) {
                    Text("Stable").tag(UpdateChannel.stableOnly)
                    Text("Include previews").tag(UpdateChannel.includingPreviews)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(center.state == .downloading || center.state == .cancelling)
            }
            Divider()
            result.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            UpdateConsent(store: center.store)
            if center.offersIssueLink { Link("Continue to GitHub", destination: Constants.issuesURL) }
            HStack {
                Spacer()
                actions
            }
        }
        .padding(22)
        .frame(minWidth: 490, minHeight: 405)
    }

    @ViewBuilder
    private var result: some View {
        switch center.state {
        case .idle:
            Text("Check GitHub for new releases on the selected channel.")
        case .checking:
            ProgressView("Checking for updates…")
        case .current:
            Label("Rebrab is up to date on this channel.", systemImage: "checkmark.circle")
        case let .available(release):
            VStack(alignment: .leading, spacing: 8) {
                Text("Rebrab \(release.version) is available").font(.headline)
                if !release.notes.isEmpty {
                    ScrollView {
                        Text(verbatim: release.notes)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Link("View Release on GitHub", destination: release.page)
            }
        case .downloading:
            ProgressView("Downloading and verifying the disk image and app…")
        case .cancelling:
            ProgressView("Cancelling…")
        case let .saved(url):
            VStack(alignment: .leading, spacing: 8) {
                Label("Verified \(url.lastPathComponent)", systemImage: "checkmark.shield")
                    .font(.headline)
                Text("Quit Rebrab before replacing it. Open the disk image in Finder, drag Rebrab into Applications, then eject the disk image and open Rebrab from Applications.")
            }
        case let .failed(failure):
            Label(Self.explanation(failure), systemImage: "exclamationmark.triangle")
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch center.state {
        case .checking, .downloading:
            Button("Cancel") { center.cancel() }.keyboardShortcut(.cancelAction)
        case .cancelling:
            EmptyView()
        default:
            Button("Check Now") { center.check() }
            if case let .available(release) = center.state {
                Button("Download and Verify…") { center.chooseDestination(for: release) }
                    .buttonStyle(.borderedProminent)
            }
            if case let .saved(url) = center.state {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private static func explanation(_ failure: UpdateFailure) -> LocalizedStringResource {
        switch failure {
        case .metadata: "Rebrab couldn’t check the release information on GitHub. Try again later."
        case .download: "Rebrab couldn’t download the disk image. Check your connection and try again."
        case .verification: "Rebrab couldn’t verify this update or its compatibility with your Mac. The download was discarded."
        case .detach: "Rebrab couldn’t eject the temporary disk. Eject it in Disk Utility before trying again."
        case .save: "Rebrab couldn’t save this disk image. Choose a new .dmg file on a local disk."
        }
    }
}

struct UpdateConsent: View {
    @AppStorage private var automatic: Bool
    @AppStorage private var reduceOnBattery: Bool

    init(store: UserDefaults = Defaults.store) {
        _automatic = AppStorage(wrappedValue: false, UpdateCenter.automaticKey, store: store)
        _reduceOnBattery = AppStorage(wrappedValue: true, UpdateCenter.batteryKey, store: store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $automatic) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Check for updates automatically")
                    Group {
                        if reduceOnBattery {
                            Text("Rebrab checks GitHub once a day, or every two days on battery. You can always check manually. Downloads start only when you ask.")
                        } else {
                            Text("Rebrab checks GitHub once a day. You can always check manually. Downloads start only when you ask.")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle("Check every two days on battery", isOn: $reduceOnBattery)
                .disabled(!automatic)
        }
    }
}

/// An issue link never starts a request. A manual update check is always optional.
struct UpdateBeforeReporting: ViewModifier {
    @Environment(\.openURL) private var openURL
    @State private var suggested: UpdateCenter.ReportPrompt?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                if url == Constants.issuesURL, let prompt = UpdateCenter.reportPrompt(in: Defaults.store, installed: Constants.versionString) {
                    suggested = prompt
                } else {
                    openURL(url)
                }
                return .handled
            })
            .alert(
                suggested == .offerCheck ? Text("Check for a fix first?") : Text("A newer version is available"),
                isPresented: Binding(get: { suggested != nil }, set: { if !$0 { suggested = nil } }),
                presenting: suggested
            ) { _ in
                Button("Continue to GitHub") { openURL(Constants.issuesURL) }
                Button("Check for Updates…") { UpdateCenter.shared.show(checkNow: true, reporting: true) }
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                switch prompt {
                case let .available(version):
                    Text("Rebrab \(version) may fix this issue. You can still report it now.")
                case .offerCheck:
                    Text("Check GitHub for a newer release, or go straight to the issue tracker.")
                }
            }
    }
}
