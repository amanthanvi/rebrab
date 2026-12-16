//
//  AudioOutputModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// The Audio Output module (S4): the CoreAudio default output and its kind, the outputs to
/// switch to and the volume (ADR 0016 §3; NS-AUD-003, 004). The system's AirPlay route picker
/// is built but not drawn until the Island holds the tray open for a module's popover
/// (`AudioOutputTrayView.showsRoutePicker`).
///
/// It asks for no permission: CoreAudio's properties need none. It follows changes through
/// CoreAudio's property listeners, so it wakes only when an output, the device list or the
/// volume changes. When the output changes, the ear shows the new one for a moment.
@MainActor
public final class AudioOutputModule: NotchModule {
    public static let moduleID: ModuleID = "audioOutput"

    private let makeSystem: @MainActor () -> any AudioOutputSystem
    private var context: NotchModuleContext?

    /// What the module knows, nil while it is off.
    public private(set) var controller: AudioOutputController?

    /// A module over CoreAudio, or over `system` in tests.
    public init(system: @escaping @MainActor () -> any AudioOutputSystem = { CoreAudioOutputSystem() }) {
        makeSystem = system
    }

    public func start(context: NotchModuleContext) throws {
        // A second start without a stop leaves one set of listeners, not two.
        controller?.stop()
        self.context = context
        let controller = AudioOutputController(system: makeSystem(), context: context)
        self.controller = controller
        controller.start()
        context.log(.info, "started")
    }

    public func stop() {
        controller?.stop()
        controller = nil
        context = nil
    }

    public func compactView(for activity: ActivityID, lane _: ActivityLane) -> AnyView? {
        // "demo" is the suite's Debug demo activity (-RebrabNotchDemoActivity audioOutput).
        guard activity.module == id, [AudioOutputController.routeActivity, "demo"].contains(activity.key) else { return nil }
        guard let controller else {
            return AnyView(Image(systemName: "hifispeaker").foregroundStyle(.white).accessibilityLabel("Audio output"))
        }
        return AnyView(AudioOutputCompactView(controller: controller))
    }

    public var trayPage: NotchTrayPage? {
        guard let controller else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Audio Output"), systemImage: "hifispeaker") {
            AnyView(AudioOutputTrayView(controller: controller))
        }
    }
}
