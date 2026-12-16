//
//  WeatherEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct WeatherEditor: View {
    @Binding var settings: WeatherSettings

    var body: some View {
        TextField("Latitude (−90 to 90)", text: $settings.place.latitude)
        TextField("Longitude (−180 to 180)", text: $settings.place.longitude)
        Text("Enter decimal degrees. This step rounds coordinates to two decimal places before saving them and never uses Location Services.")
            .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        Picker("Temperature unit", selection: $settings.fahrenheit) {
            Text("Celsius").tag(false)
            Text("Fahrenheit").tag(true)
        }
        Toggle("Weather symbol", isOn: $settings.symbol)
        Toggle("Temperature", isOn: $settings.temperature)
        Toggle("Feels like", isOn: $settings.feelsLike)
        Toggle("Humidity", isOn: $settings.humidity)
        Toggle("UV index", isOn: $settings.uv)
        Toggle("Precipitation in millimeters", isOn: $settings.precipitation)
        Text("Connect Weather to a Text or menu output. While “Let widgets make web requests” is on in Settings › Widgets, Open-Meteo receives the rounded coordinates and sees your IP address when this widget starts and every 30 minutes.")
            .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        if let credit = URL(string: "https://open-meteo.com/") {
            Link("Weather data by Open-Meteo (CC BY 4.0)", destination: credit)
                .font(ThawType.caption)
        }
    }
}
