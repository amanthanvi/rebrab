//
//  HelperLanguage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Each embedded app has its own defaults domain. Forward the resolved UI
/// language for this run only, without writing the user's system preferences.
nonisolated enum HelperLanguage {
    static func arguments(for tag: String? = Bundle.main.preferredLocalizations.first) -> [String] {
        guard let tag, ["en", "de", "es", "fr", "ja", "pt-BR", "zh-Hans"].contains(tag) else { return [] }
        return ["-AppleLanguages", "(\(tag))"]
    }
}
