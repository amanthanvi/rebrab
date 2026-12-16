//
//  HUDModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// The HUDs and AirPods module (S10). This part is the volume and display-brightness HUDs from
/// a media-key tap (NS-AUD-001, 002, 005). Whenever Rebrab won't
/// show the HUD, the key goes to macOS untouched, so the system's HUD shows (ADR 0016 §3).
/// Opt-in listening leaves every key with macOS unless the user approves replacement after
/// Rebrab verifies matching steps on that route. Keyboard backlight is always read-only.
/// AirPods, Bluetooth devices and the Mac's battery are `DevicesController` (NS-AUD-008 to 012).
///
/// Rebrab never posts a key. A press it takes but can't apply applies nothing more, its HUD says
/// "couldn't change", and the next press is macOS's. The HUDs ask for no permission: they read
/// Accessibility and Input Monitoring without prompting, and take no key without both. Bluetooth is
/// asked for only from the two device switches in its settings.
@MainActor
public final class HUDModule: NotchModule {
    public static let moduleID: ModuleID = "huds"
    /// The most the module may ever ask for: Bluetooth only. Input Monitoring stays in
    /// `permissions` for admission, read without prompting, and is never asked for.
    public static let mayRequest: [NotchPermission]? = [.bluetooth]

    /// Input Monitoring for the tap; Bluetooth only while a switch that needs it is on, so a profile
    /// can turn the HUDs on without it.
    public var permissions: [NotchPermission] {
        deviceSettings?.needsBluetooth == true ? [.inputMonitoring, .bluetooth] : [.inputMonitoring]
    }

    /// The app's half of admission. Without it the module takes no key.
    public var host: HUDHost?

    private let verification: HUDVerification
    private let makeVolumeSystem: @MainActor () -> any AudioOutputSystem
    private var context: NotchModuleContext?
    private var settings: HUDSettings?
    private(set) var controller: HUDController?
    /// What the controller makes; tests stand in for the system here.
    var controllerParts = HUDControllerParts()
    private var devices: DevicesController?
    private var deviceSettings: DeviceSettings?
    private let makeDevices: DeviceSources

    /// - Parameters:
    ///   - verification: Which parts S10's live checks have confirmed; until then their keys go to
    ///     macOS. Tests confirm them all.
    ///   - volumeSystem: The HUD's own output system, never the Audio Output module's.
    public init(
        verification: HUDVerification = .shipped,
        devices: DeviceSources = .system,
        volumeSystem: @escaping @MainActor () -> any AudioOutputSystem = {
            CoreAudioOutputSystem(queue: DispatchQueue(label: "com.amanthanvi.rebrab.notch.hud-writer", qos: .userInteractive))
        }
    ) {
        self.verification = verification
        makeDevices = devices
        makeVolumeSystem = volumeSystem
    }

    public func start(context: NotchModuleContext) throws {
        self.context = context
        let settings = HUDSettings(defaults: context.defaults)
        self.settings = settings
        startDevices(context)
        guard let host else {
            context.log(.notice, "started without the Island's admission; keys go to macOS")
            return
        }
        let controller = HUDController(
            context: context, host: host, settings: settings, verification: verification, volumeSystem: makeVolumeSystem(), parts: controllerParts
        )
        self.controller = controller
        controller.start()
        context.log(.notice, "started")
    }

    public func stop() {
        devices?.stop()
        devices = nil
        deviceSettings = nil
        controller?.stop()
        controller = nil
        settings = nil
        context = nil
    }

    // For the device parts' extension.
    var devicesSources: DeviceSources { makeDevices }
    var currentDeviceSettings: DeviceSettings? { deviceSettings }
    var currentDevices: DevicesController? { devices }
    var currentContext: NotchModuleContext? { context }

    func setDevices(_ controller: DevicesController, settings: DeviceSettings) {
        devices = controller
        deviceSettings = settings
    }

    /// Only the suite's Debug demo activity (`-RebrabNotchDemoActivity huds`) draws in an ear; the
    /// HUD itself draws in the overlay lane.
    public func compactView(for activity: ActivityID, lane _: ActivityLane) -> AnyView? {
        guard activity.module == id, activity.key != HUDPresenter.activityKey else { return nil }
        return AnyView(Image(systemName: "speaker.wave.2").foregroundStyle(.white))
    }

    public func bannerView(for activity: ActivityID) -> AnyView? {
        if activity.module == id, let model = devices?.model, model.banners[activity.key] != nil {
            return AnyView(DeviceBannerView(model: model, key: activity.key))
        }
        guard activity.module == id, activity.key == HUDPresenter.activityKey, let model = controller?.presenter.model else { return nil }
        return AnyView(HUDView(model: model))
    }

    public func settingsView() -> AnyView? {
        guard let settings else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 12) {
            HUDSettingsView(settings: settings, controller: controller, verification: verification)
            devicesSettingsView()
        })
    }
}

/// The HUDs' settings under the module's switch.
struct HUDSettingsView: View {
    @Bindable var settings: HUDSettings
    let controller: HUDController?
    let verification: HUDVerification

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !verification.volume || !verification.brightness {
                Toggle("Show hardware levels", isOn: $settings.showsSystemLevels)
                Text("By default macOS handles the keys and Rebrab shows the resulting levels alongside the system indicator.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if verification.volume || settings.showsSystemLevels {
                row("Volume HUD", isOn: $settings.showsVolume, seconds: $settings.volumeSeconds)
            }
            if verification.brightness || settings.showsSystemLevels {
                row("Brightness HUD", isOn: $settings.showsBrightness, seconds: $settings.brightnessSeconds)
            }
            if settings.showsSystemLevels {
                row("Keyboard backlight HUD", isOn: $settings.showsKeyboard, seconds: $settings.keyboardSeconds)
                if settings.showsKeyboard {
                    Text("Requires keyboard illumination keys and a single keyboard that reports its backlight level.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let controller, controller.isPaused {
                HStack {
                    Text("HUDs paused, keys go to macOS").font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Resume") { controller.resume() }
                }
            } else if let controller, settings.showsSystemLevels || verification.volume || verification.brightness {
                listenerStatus(controller)
            }
        }
        .onChange(of: settings.showsSystemLevels) { controller?.syncParts() }
        .onChange(of: settings.showsKeyboard) { controller?.syncParts() }
        .onChange(of: settings.showsVolume) { controller?.syncParts() }
        .onChange(of: settings.showsBrightness) { controller?.syncParts() }
    }

    @ViewBuilder
    private func listenerStatus(_ controller: HUDController) -> some View {
        if let reason = controller.blockedReason {
            Text(reason).font(.caption).foregroundStyle(.secondary)
        } else if controller.isListening {
            Label("Listening for media keys", systemImage: "keyboard")
                .font(.caption)
                .foregroundStyle(.secondary)
            if settings.showsSystemLevels, settings.showsVolume || settings.showsBrightness {
                HUDReplacementView(controller: controller)
            }
            if controller.systemLevels.unavailable.contains(.keyboard) {
                Text("The keyboard backlight level is unavailable.").font(.caption).foregroundStyle(.secondary)
            }
            if controller.systemLevels.unavailable.contains(.volume) {
                Text("The current output does not report an adjustable volume.").font(.caption).foregroundStyle(.secondary)
            }
            if controller.systemLevels.unavailable.contains(.brightness) {
                Text("Rebrab could not read the built-in display brightness.").font(.caption).foregroundStyle(.secondary)
            }
        }
        Text("In full screen, with an auto-hidden menu bar or when a Focus quiets the notch, only the macOS indicator appears.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func row(_ title: LocalizedStringKey, isOn: Binding<Bool>, seconds: Binding<TimeInterval>) -> some View {
        HStack {
            Toggle(title, isOn: isOn)
            Spacer()
            Picker("Show for", selection: seconds) {
                ForEach(NotchBannerDuration.hudChoices, id: \.self) { Text(NotchBannerDuration.label($0)).tag($0) }
            }
            .fixedSize()
            .disabled(!isOn.wrappedValue)
            .accessibilityLabel(Text("Show for"))
        }
    }
}
