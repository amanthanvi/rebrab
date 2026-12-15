//
//  HUDModule+Devices.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// Where the HUDs module's device parts read from: the system in the app, fakes in tests.
@MainActor
public struct DeviceSources {
    var bluetooth: () -> any BluetoothDeviceSource
    var batteries: () -> any DeviceBatteryReader
    var power: () -> any MacPowerSource

    public static var system: DeviceSources {
        DeviceSources(
            bluetooth: { IOBluetoothDeviceSource() },
            batteries: { NoDeviceBatteryReader() },
            power: { IOKitMacPowerSource() }
        )
    }
}

extension HUDModule {
    func startDevices(_ context: NotchModuleContext) {
        let settings = DeviceSettings(defaults: context.defaults)
        let controller = DevicesController(
            context: context,
            settings: settings,
            bluetooth: devicesSources.bluetooth(),
            batteries: devicesSources.batteries(),
            power: devicesSources.power()
        )
        setDevices(controller, settings: settings)
        controller.start()
    }

    @ViewBuilder
    func devicesSettingsView() -> some View {
        if let settings = currentDeviceSettings, let model = currentDevices?.model {
            DeviceSettingsView(
                settings: settings,
                model: model,
                requestBluetooth: { [weak self] in self?.currentDevices?.requestBluetooth() },
                changed: { [weak self] in self?.currentDevices?.sync() }
            )
        }
    }
}
