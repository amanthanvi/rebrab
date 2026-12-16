//
//  AppearanceGradient.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import ThawUI

nonisolated extension ThawGradient {
    static let editorStopLimit = 16

    /// Multiply the whole gradient's opacity by each stop's alpha, including a fade to clear.
    func applyingOpacity(_ opacity: Double) -> Self {
        let strength = opacity.clamped(to: 0 ... 1)
        return Self(stops: stops.map { $0.withAlpha($0.color.alpha * strength) }, angle: angle)
    }

    /// Split the largest gap. The interpolated color keeps the gradient unchanged until the user edits the stop.
    @MainActor
    mutating func insertStop() {
        guard stops.count < Self.editorStopLimit else { return }
        guard stops.count >= 2 else {
            stops = Self.defaultMenuBarTint.stops
            return
        }
        stops.sort { $0.location < $1.location }
        let locations = [CGFloat.zero] + stops.map(\.location) + [CGFloat(1)]
        let intervals = zip(locations, locations.dropFirst())
        guard let gap = intervals.max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return }
        let midpoint = (gap.0 + gap.1) / 2
        let color = self.color(at: midpoint) ?? .black
        let index = stops.firstIndex { $0.location >= midpoint } ?? stops.endIndex
        stops.insert(.stop(color, location: midpoint), at: index)
    }

    /// Keep the stop between its neighbors, so dragging the slider never changes which color it edits.
    mutating func editStop(at index: Int, color: CGColor? = nil, position: Double? = nil) {
        guard stops.indices.contains(index) else { return }
        if let color {
            stops[index].color = color
        }
        if let position, position.isFinite {
            let low = index == 0 ? 0 : stops[index - 1].location
            let high = index + 1 == stops.count ? 1 : stops[index + 1].location
            guard low <= high else { return }
            stops[index].location = CGFloat(position).clamped(to: low ... high)
        }
    }

    mutating func removeStop(at index: Int) {
        guard stops.count > 2, stops.indices.contains(index) else { return }
        stops.remove(at: index)
    }
}
