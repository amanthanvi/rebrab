//
//  ConditionRowEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import TriggersCore
import UniformTypeIdentifiers

extension Binding where Value == Condition {
    /// The payload of one kind of condition as its own binding, so a kind's editor needs no case matching.
    func payload<T: Sendable>(_ extract: @escaping @Sendable (Condition) -> T?, _ wrap: @escaping @Sendable (T) -> Condition, default fallback: T) -> Binding<T> {
        Binding<T>(get: { extract(wrappedValue) ?? fallback }, set: { wrappedValue = wrap($0) })
    }
}

/// One condition in a trigger: the kind, then that kind's settings.
struct ConditionRowEditor: View {
    @Binding var row: TriggerDraft.Row
    let manager: TriggersManager
    let canRemove: Bool
    let remove: () -> Void

    private var kind: Binding<ConditionKind> {
        Binding(
            get: { ConditionKind(row.condition) ?? .batteryLevel },
            set: { newKind in
                if ConditionKind(row.condition) != newKind {
                    row.condition = newKind.condition
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            if row.isNested {
                Text(row.condition.summary())
                    .accessibilityLabel("Combined condition: \(row.condition.summary())")
                Text("This combination can't be edited here. Remove it to start again.")
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
            } else {
                Picker("Condition", selection: kind) {
                    ForEach(ConditionKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .accessibilityLabel("Kind of condition")
                details
            }
            if canRemove {
                Button("Remove Condition", role: .destructive, action: remove)
                    .accessibilityLabel("Remove condition: \(row.condition.summary())")
            }
        }
        .padding(.vertical, ThawSpacing.tight)
    }

    @ViewBuilder
    private var details: some View {
        switch row.condition {
        case .batteryLevel:
            BatteryEditor(value: $row.condition.payload({ if case let .batteryLevel(c) = $0 { c } else { nil } }, Condition.batteryLevel, default: .init()))
        case .power:
            Picker("When", selection: $row.condition.payload({ if case let .power(c) = $0 { c.kind } else { nil } }, { Condition.power(.init(kind: $0)) }, default: .onBattery)) {
                Text("Running on battery").tag(PowerCondition.Kind.onBattery)
                Text("Plugged in").tag(PowerCondition.Kind.onPower)
                Text("Charging").tag(PowerCondition.Kind.charging)
            }
            .accessibilityLabel("Power source condition")
        case .wifi:
            WiFiEditor(value: $row.condition.payload({ if case let .wifi(c) = $0 { c } else { nil } }, Condition.wifi, default: .init()), manager: manager)
        case .place:
            PlaceEditor(value: $row.condition.payload({ if case let .place(c) = $0 { c } else { nil } }, Condition.place, default: .init()), manager: manager)
        case .schedule:
            ScheduleEditor(value: $row.condition.payload({ if case let .schedule(c) = $0 { c } else { nil } }, Condition.schedule, default: .init()))
        case .dateRange:
            DateRangeEditor(value: $row.condition.payload({ if case let .dateRange(c) = $0 { c } else { nil } }, Condition.dateRange, default: .init()))
        case .display:
            DisplayEditor(value: $row.condition.payload({ if case let .display(c) = $0 { c } else { nil } }, Condition.display, default: .init()))
        case .appRunning:
            AppEditor(value: $row.condition.payload({ if case let .appRunning(c) = $0 { c } else { nil } }, Condition.appRunning, default: .init()), title: "App to watch for")
        case .appFrontmost:
            AppEditor(value: $row.condition.payload({ if case let .appFrontmost(c) = $0 { c } else { nil } }, Condition.appFrontmost, default: .init()), title: "App to watch for")
        case .focus:
            FocusEditor(value: $row.condition.payload({ if case let .focus(c) = $0 { c } else { nil } }, Condition.focus, default: .init()))
        case .script:
            ScriptEditor(value: $row.condition.payload({ if case let .script(c) = $0 { c } else { nil } }, Condition.script, default: .init()))
        case .timeMachine, .screenWidth, .screenSharing, .recording, .vpn, .audioOutput, .powerState, .activeSpace, .bluetooth:
            DeviceConditionEditor(condition: $row.condition, manager: manager)
        case .all, .any:
            EmptyView()
        }
    }
}

private struct BatteryEditor: View {
    @Binding var value: BatteryLevelCondition

    var body: some View {
        HStack {
            Picker("Battery is", selection: $value.threshold) {
                Text("Below").tag(Threshold.below)
                Text("Above").tag(Threshold.above)
            }
            .accessibilityLabel("Battery compared with the level")
            Stepper(value: $value.percent, in: 1 ... 99, step: 5) {
                Text("\(value.percent)%")
            }
            .accessibilityLabel("Battery percentage")
            .accessibilityValue("\(value.percent) percent")
        }
    }
}

private struct WiFiEditor: View {
    @Binding var value: WiFiCondition
    let manager: TriggersManager
    /// What is typed, kept as typed so a space inside a name isn't trimmed away as it is entered.
    @State private var text = ""

    private static func parse(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        Picker("Wi-Fi", selection: $value.kind) {
            Text("Connected to a network").tag(WiFiCondition.Kind.connectedTo)
            Text("Not connected").tag(WiFiCondition.Kind.notConnected)
        }
        .accessibilityLabel("Wi-Fi condition")
        if value.kind == .connectedTo {
            TextField("Networks", text: $text, prompt: Text("Network names, separated by commas"))
                .accessibilityLabel("Wi-Fi network names, separated by commas")
                .onAppear { text = value.networks.joined(separator: ", ") }
                .onChange(of: text) { value.networks = Self.parse(text) }
            if case let .connected(ssid?) = manager.environment.wifi, !value.networks.contains(ssid) {
                Button("Add \(ssid)") {
                    value.networks.append(ssid)
                    text = value.networks.joined(separator: ", ")
                }
                .accessibilityLabel("Add the current network, \(ssid)")
            }
        }
    }
}

private struct PlaceEditor: View {
    @Binding var value: PlaceCondition
    let manager: TriggersManager
    @State private var message: String?

    var body: some View {
        Picker("The Mac is", selection: $value.isInside) {
            Text("At").tag(true)
            Text("Away from").tag(false)
        }
        .accessibilityLabel("Inside or away from the place")
        TextField("Name", text: $value.name, prompt: Text("Name of the place"))
            .accessibilityLabel("Name of the place")
        HStack {
            TextField("Latitude", value: $value.latitude, format: .number.precision(.fractionLength(0 ... 5)))
                .accessibilityLabel("Latitude in degrees")
            TextField("Longitude", value: $value.longitude, format: .number.precision(.fractionLength(0 ... 5)))
                .accessibilityLabel("Longitude in degrees")
        }
        Button("Use Current Location") { useCurrentLocation() }
            .accessibilityLabel("Fill in the place from where this Mac is now")
        if let message {
            Text(message)
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
        }
        if case let .fix(_, _, accuracy) = manager.environment.location, accuracy > value.radius {
            Text("The Mac's latest location is only good to about \(Int(accuracy)) m, coarser than this place's radius, so it may not be recognised. A larger radius helps.")
                .font(ThawType.caption)
                .foregroundStyle(.orange)
        }
        Slider(value: $value.radius, in: PlaceCondition.radiusRange, step: 50) {
            Text("Radius \(Int(value.radius)) m")
        }
        .accessibilityLabel("Radius of the place in meters")
        .accessibilityValue("\(Int(value.radius)) meters")
    }

    private func useCurrentLocation() {
        guard manager.permissionState(.location).isGranted else {
            manager.requestPermission(.location)
            message = String(localized: "Rebrab needs Location access to find where this Mac is. Allow it, then try again.")
            return
        }
        message = String(localized: "Looking for this Mac's location.")
        Task {
            if let place = await manager.currentPlace() {
                value.latitude = place.latitude
                value.longitude = place.longitude
                message = nil
            } else {
                message = String(localized: "Rebrab could not find this Mac's location. Enter the coordinates by hand.")
            }
        }
    }
}

private struct ScheduleEditor: View {
    @Binding var value: ScheduleCondition

    /// Today at this wall-clock time, so a day the clocks change doesn't shift the time shown.
    private func date(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now, matchingPolicy: .nextTime) ?? .now
    }

    private func minute(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    var body: some View {
        DatePicker("From", selection: Binding(get: { date(value.startMinute) }, set: { value.startMinute = minute($0) }), displayedComponents: .hourAndMinute)
            .accessibilityLabel("Start time")
        DatePicker("Until", selection: Binding(get: { date(value.endMinute) }, set: { value.endMinute = minute($0) }), displayedComponents: .hourAndMinute)
            .accessibilityLabel("End time")
        if value.startMinute == value.endMinute {
            Text("Choose different start and end times.")
                .font(ThawType.caption)
                .foregroundStyle(.orange)
        } else if value.startMinute > value.endMinute {
            Text("This window runs past midnight and belongs to the day it starts on.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
        }
        HStack(spacing: ThawSpacing.tight) {
            let calendar = Calendar.current
            ForEach(0 ..< 7, id: \.self) { offset in
                let weekday = (calendar.firstWeekday - 1 + offset) % 7 + 1
                Toggle(calendar.veryShortWeekdaySymbols[weekday - 1], isOn: Binding(
                    get: { value.weekdays.contains(weekday) },
                    set: { selected in
                        if selected {
                            value.weekdays.insert(weekday)
                        } else {
                            value.weekdays.remove(weekday)
                        }
                    }
                ))
                .toggleStyle(.button)
                .accessibilityLabel(calendar.weekdaySymbols[weekday - 1])
            }
        }
    }
}

private struct DateRangeEditor: View {
    @Binding var value: DateRangeCondition

    private func optionalDate(_ keyPath: WritableKeyPath<DateRangeCondition, Date?>, _ title: LocalizedStringKey) -> some View {
        let isOn = Binding(
            get: { value[keyPath: keyPath] != nil },
            set: { value[keyPath: keyPath] = $0 ? Calendar.current.startOfDay(for: .now) : nil }
        )
        return HStack {
            Toggle(title, isOn: isOn)
            if isOn.wrappedValue {
                DatePicker(title, selection: Binding(get: { value[keyPath: keyPath] ?? .now }, set: { value[keyPath: keyPath] = $0 }), displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }
        }
    }

    var body: some View {
        optionalDate(\.start, "From")
        optionalDate(\.end, "Until")
        Text("Both days are included. Leave one off to keep it open.")
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
    }
}

private struct DisplayEditor: View {
    @Binding var value: DisplayCondition

    private var names: [String] {
        let current = NSScreen.screens.map(\.localizedName)
        return value.name.map { current.contains($0) ? current : current + [$0] } ?? current
    }

    var body: some View {
        Picker("Displays", selection: $value.kind) {
            Text("A display is connected").tag(DisplayCondition.Kind.connected)
            Text("A display is not connected").tag(DisplayCondition.Kind.disconnected)
            Text("At least this many displays").tag(DisplayCondition.Kind.countAtLeast)
            Text("At most this many displays").tag(DisplayCondition.Kind.countAtMost)
        }
        .accessibilityLabel("Display condition")
        switch value.kind {
        case .connected, .disconnected:
            Picker("Which display", selection: $value.name) {
                Text("Any external display").tag(String?.none)
                ForEach(names, id: \.self) { name in
                    Text(name).tag(String?.some(name))
                }
            }
            .accessibilityLabel("Which display")
        case .countAtLeast, .countAtMost:
            Stepper(value: $value.count, in: 1 ... 16) {
                Text("\(value.count) displays")
            }
            .accessibilityLabel("Number of displays")
            .accessibilityValue("\(value.count)")
        }
    }
}

private struct AppEditor: View {
    @Binding var value: AppCondition
    let title: LocalizedStringKey
    @State private var isChoosing = false
    @State private var errorMessage: String?

    var body: some View {
        ControlRow(title: title) {
            Text(value.name.isEmpty ? String(localized: "None") : value.name)
                .foregroundStyle(ThawInk.supporting)
            Button("Choose App") { isChoosing = true }
                .accessibilityLabel("Choose the app to watch for")
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.application]) { result in
            if let chosen = TriggerAppPicker.read(result, onError: { errorMessage = $0 }) {
                value = chosen
            }
        }
        .alert("Choose App", isPresented: Binding(get: { errorMessage != nil }, set: {
            if !$0 {
                errorMessage = nil
            }
        })) {} message: {
            Text(errorMessage ?? "")
        }
    }
}

private struct FocusEditor: View {
    @Binding var value: FocusCondition

    var body: some View {
        Picker("Focus", selection: $value.isOn) {
            Text("A Focus is on").tag(true)
            Text("No Focus is on").tag(false)
        }
        .accessibilityLabel("Focus condition")
        Text("macOS tells Rebrab only whether some Focus is on, not which one.")
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
    }
}

private struct ScriptEditor: View {
    @Binding var value: ScriptCondition
    @State private var isChoosing = false

    var body: some View {
        ControlRow(title: "Script") {
            Text(value.path.isEmpty ? String(localized: "None") : (value.path as NSString).lastPathComponent)
                .foregroundStyle(ThawInk.supporting)
                .help(value.path)
            Button("Choose Script") { isChoosing = true }
                .accessibilityLabel("Choose the script to run")
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.item]) { result in
            if case let .success(url) = result { value.chooseFile(url) }
        }
        if !value.path.isEmpty, !value.hasCurrentSelection {
            Text("Paused. Choose the script again, then save the trigger.")
                .font(ThawType.caption).foregroundStyle(.orange)
        }
        Text("Choose an executable or AppleScript file up to 32 MiB. Choose it again if it changes or Triggers restarts. Script bundles aren’t supported.")
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
        Stepper(value: $value.intervalSeconds, in: ScriptCondition.intervalRange, step: 5) {
            Text("Run every \(Int(value.intervalSeconds)) seconds")
        }
        .accessibilityLabel("Seconds between runs")
        .accessibilityValue("\(Int(value.intervalSeconds)) seconds")
        Stepper(value: $value.timeoutSeconds, in: ScriptCondition.timeoutRange) {
            Text("Stop it after \(Int(value.timeoutSeconds)) seconds")
        }
        .accessibilityLabel("Seconds before the script is stopped")
        .accessibilityValue("\(Int(value.timeoutSeconds)) seconds")
        Text("The condition holds when the script prints 1, yes or true as its first line. Output past 64 KiB counts as a failure. The script runs with the same Location, Focus and Bluetooth access as this module, so anything it starts can read them too.")
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
    }
}
