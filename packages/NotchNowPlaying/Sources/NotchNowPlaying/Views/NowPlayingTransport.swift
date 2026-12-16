//
//  NowPlayingTransport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// Play/pause, previous and next, tied to the destination shown with them.
struct NowPlayingTransport: View {
    let controller: NowPlayingController
    let pressed: NowPlayingPress
    let playing: Bool
    let canControl: Bool
    let needsAutomation: Bool
    let automationDenied: Bool

    init(controller: NowPlayingController) {
        self.controller = controller
        pressed = controller.currentPress
        playing = controller.isPlaying
        canControl = controller.canControl && !controller.scriptedAutomationDenied
        needsAutomation = controller.scriptedPlayerNeedsAutomation
        automationDenied = controller.scriptedAutomationDenied
    }

    var body: some View {
        TransportControls(transport: self)
            // A button tracking a press must retain the instance the user saw.
            .id(pressed.instance)
            .fixedSize(horizontal: false, vertical: true)
            // Refresh the system's grant after a trip to Settings, without asking the player.
            .onAppear { controller.updateAutomationNeed() }
    }

    var caption: String? {
        guard let name = pressed.destinationName else { return nil }
        if automationDenied {
            return String(localized: "Automation for \(name) is off, so the controls can't reach it.")
        }
        if needsAutomation {
            return String(localized: "Controlling \(name) directly. Rebrab asks for permission the first time you use a control.")
        }
        return String(localized: "Controlling \(name) directly.")
    }

    /// Preserves the press's target before any await on the main actor.
    static func press(_ action: @escaping @MainActor () async -> Void) {
        Task.immediate { await action() }
    }
}

private struct TransportControls: NSViewRepresentable {
    let transport: NowPlayingTransport

    func makeNSView(context _: Context) -> NowPlayingTransportView {
        NowPlayingTransportView()
    }

    func updateNSView(_ view: NowPlayingTransportView, context _: Context) {
        let playing = transport.playing
        configure(view.previous, symbol: "backward.fill", control: .previous, command: .previousTrack)
        configure(view.playPause, symbol: playing ? "pause.fill" : "play.fill", control: playing ? .pause : .play, command: playing ? .pause : .play)
        configure(view.next, symbol: "forward.fill", control: .next, command: .nextTrack)
        let caption = transport.caption
        view.caption.stringValue = caption ?? ""
        view.caption.isHidden = caption == nil
        view.permissionLink.isHidden = !transport.automationDenied || transport.pressed.destinationName == nil
    }

    private func configure(_ button: NowPlayingTransportButton, symbol: String, control: NowPlayingControlName, command: ScriptedCommand) {
        let label = control.label(in: transport.pressed.destinationName)
        let configuration = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.isEnabled = transport.canControl
        button.performCommand = {
            NowPlayingTransport.press { await transport.controller.transport(command, pressedFor: transport.pressed) }
        }
    }
}

/// Keeps the native controls stable while the track and permission display update.
final class NowPlayingTransportView: NSStackView {
    let caption = NSTextField(wrappingLabelWithString: "")
    let permissionLink = NSButton(title: String(localized: "Turn it on"), target: nil, action: nil)
    let previous = NowPlayingTransportButton()
    let playPause = NowPlayingTransportButton()
    let next = NowPlayingTransportButton()

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 3
        let controls = NSStackView(views: [previous, playPause, next, permissionLink])
        controls.spacing = 22
        controls.setCustomSpacing(12, after: next)
        addArrangedSubview(controls)
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .white.withAlphaComponent(0.7)
        addArrangedSubview(caption)
        permissionLink.isBordered = false
        permissionLink.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        permissionLink.contentTintColor = .linkColor
        permissionLink.setAccessibilityRole(.link)
        permissionLink.setAccessibilityURL(NowPlayingTrayView.automationSettings)
        permissionLink.target = self
        permissionLink.action = #selector(openAutomationSettings)
    }

    required init?(coder _: NSCoder) { nil }

    @objc private func openAutomationSettings() {
        NSWorkspace.shared.open(NowPlayingTrayView.automationSettings)
    }
}

final class NowPlayingTransportButton: NSButton {
    var performCommand: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .white
        target = self
        action = #selector(invoke)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 28), heightAnchor.constraint(equalToConstant: 24)])
    }

    required init?(coder _: NSCoder) { nil }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    @objc private func invoke() {
        performCommand?()
    }
}

enum NowPlayingControlName {
    case previous, play, pause, next, position

    func label(in destination: String?) -> String {
        switch (self, destination) {
        case (.previous, let name?): String(localized: "Previous in \(name)")
        case (.play, let name?): String(localized: "Play in \(name)")
        case (.pause, let name?): String(localized: "Pause in \(name)")
        case (.next, let name?): String(localized: "Next in \(name)")
        case (.position, let name?): String(localized: "Position in \(name)")
        case (.previous, nil): String(localized: "Previous")
        case (.play, nil): String(localized: "Play")
        case (.pause, nil): String(localized: "Pause")
        case (.next, nil): String(localized: "Next")
        case (.position, nil): String(localized: "Position")
        }
    }
}
