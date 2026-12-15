//
//  AppearanceSettings.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation

/// Model for the Appearance page's settings that live outside the menu bar look.
@MainActor
@Observable
final class AppearanceSettings: SettingsPageModel {
    /// Whether every display's corners are drawn rounded, like a MacBook's
    /// top corners, with screenCornerRadius.
    var roundScreenCorners = Defaults.DefaultValue.roundScreenCorners {
        didSet {
            guard oldValue != roundScreenCorners else { return }
            Defaults.set(roundScreenCorners, forKey: .roundScreenCorners)
        }
    }

    var screenCornerRadius = Defaults.DefaultValue.screenCornerRadius {
        didSet {
            guard oldValue != screenCornerRadius else { return }
            Defaults.set(screenCornerRadius, forKey: .screenCornerRadius)
        }
    }

    /// The color palettes saved from the Appearance pane, stored as JSON.
    var colorPalettes = [ColorPalette]() {
        didSet {
            guard oldValue != colorPalettes else { return }
            do {
                Defaults.set(try JSONEncoder().encode(colorPalettes), forKey: .colorPalettes)
            } catch {
                DiagLog(category: "AppearanceSettings").error("Error encoding color palettes: \(error)")
            }
        }
    }

    func performSetup() {
        loadInitialState()
    }

    func loadInitialState() {
        Defaults.ifPresent(key: .roundScreenCorners, assign: &roundScreenCorners)
        Defaults.ifPresent(key: .screenCornerRadius, assign: &screenCornerRadius)
        if let data = Defaults.data(forKey: .colorPalettes) {
            do {
                colorPalettes = try ColorPalette.decodeStored(data)
            } catch {
                DiagLog(category: "AppearanceSettings").error("Error decoding color palettes: \(error)")
            }
        }
    }
}
