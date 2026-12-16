//
//  AppearanceGradientStops.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Every color and position can also be edited without dragging the stops in the popover.
struct AppearanceGradientStops: View {
    @Binding var gradient: ThawGradient
    @State private var expanded = false

    var body: some View {
        ButtonDisclosure(
            isExpanded: $expanded,
            hint: Text("Change the color, transparency and position of each gradient stop.")
        ) {
            Text("Gradient stops (\(gradient.stops.count))")
        } content: {
            VStack(alignment: .leading, spacing: ThawSpacing.base) {
                ForEach(Array(gradient.stops.indices), id: \.self) { index in
                    stop(at: index)
                }
                if gradient.stops.count < ThawGradient.editorStopLimit {
                    Button("Add Color Stop", systemImage: "plus") {
                        gradient.insertStop()
                    }
                    .help("Adds a color in the widest gap.")
                }
            }
        }
    }

    private func stop(at index: Int) -> some View {
        let color = Binding<CGColor>(
            get: { gradient.stops.indices.contains(index) ? gradient.stops[index].color : .black },
            set: { gradient.editStop(at: index, color: $0) }
        )
        let position = Binding<Double>(
            get: { gradient.stops.indices.contains(index) ? gradient.stops[index].location : 0 },
            set: { gradient.editStop(at: index, position: $0) }
        )
        return HStack(spacing: ThawSpacing.base) {
            ColorPicker("Color stop \(index + 1)", selection: color, supportsOpacity: true)
                .labelsHidden()
                .accessibilityLabel("Color stop \(index + 1)")
            Slider(value: position, in: 0 ... 1, step: 0.01) {
                Text("Position of stop \(index + 1)")
            }
            .labelsHidden()
            .accessibilityLabel("Position of stop \(index + 1)")
            .accessibilityValue(Text(position.wrappedValue, format: .percent))
            Text(position.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
                .frame(width: 48, alignment: .trailing)
            Button("Remove color stop \(index + 1)", systemImage: "minus.circle") {
                gradient.removeStop(at: index)
            }
            .labelStyle(.iconOnly)
            .disabled(gradient.stops.count <= 2)
        }
    }
}
