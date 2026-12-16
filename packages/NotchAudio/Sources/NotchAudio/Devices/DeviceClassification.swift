//
//  DeviceClassification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A device's SDP Device ID record (PnP Information, service class 0x1200), as read through the
/// public SDP API (S10 plan §9). Any field may be missing.
struct DeviceIDRecord: Sendable, Hashable {
    /// Attribute 0x0205: 1 is the Bluetooth SIG, 2 is the USB Implementers Forum.
    var vendorIDSource: Int?
    /// Attribute 0x0201.
    var vendorID: Int?
    /// Attribute 0x0202.
    var productID: Int?

    static let vendorIDSourceBluetoothSIG = 1
    static let apple = 0x004C
}

/// What a connected Bluetooth device is, for its banner.
enum DeviceKind: Sendable, Equatable {
    /// An AirPods or Beats model, by its Device ID product.
    case airPods(product: Int)
    case beats(product: Int)
    /// Anything not confirmed by its Device ID records, a name match included.
    case generic

    var fallbackName: String {
        switch self {
        case .airPods: String(localized: "AirPods")
        case .beats: String(localized: "Beats")
        case .generic: String(localized: "A Bluetooth device")
        }
    }

    var isAudioAccessory: Bool {
        self != .generic
    }
}

/// Classifies a device from its Device ID records only (S10 plan §9). The name is never used. Every
/// record must name the same (vendor ID source, vendor, product); a conflict, a missing field or a
/// product not listed here leaves the device generic. Different products stay distinct.
enum DeviceClassifier {
    // Where the IDs come from (#123 round 3). None is confirmed against a device here: the user's
    // device check, with sanitized SDP captures, confirms them, and an unlisted or wrong one leaves
    // the device generic, which is the fallback.
    //
    // [W] The Apple Wiki, "Bluetooth PIDs", revision 345145 (theapplewiki.com): a table of Apple's
    //     Bluetooth Classic vendor 0x004C product IDs, sourced there to macOS's CoreTypes and
    //     MobileCoreTypes Info.plists and the Beats Android app. Classic product IDs are the field an
    //     SDP Device ID record carries.
    // [O] OpenPods (github.com/adolfintel/OpenPods), commit 9cd800875f594fa6eb7325dd33d9216c476a5782,
    //     app/src/main/java/com/dosse/airpods/pods/PodsStatus.java, its model table: IDs read from
    //     Apple's BLE advertisement manufacturer data, not from SDP. Values only it gives are
    //     candidates; where it reads only one digit, the match is partial.
    // [A] Seen only in BLE-advertisement community tables; no pinned table was found: a candidate.
    //
    // Powerbeats Pro 2 still needs an SDP product ID.

    /// Apple's PnP product IDs for AirPods models. An unlisted model is generic, so it gets no banner
    /// under "AirPods and Beats".
    static let airPodsProducts: Set<Int> = [
        0x2002, // AirPods (1st generation) [W, O]
        0x200F, // AirPods (2nd generation) [W, O]
        0x2013, // AirPods (3rd generation) [W, O]
        0x200E, // AirPods Pro [W, O]
        0x2014, // AirPods Pro (2nd generation) [W, O]
        0x2024, // AirPods Pro (2nd generation, USB-C) [W, O]
        0x200A, // AirPods Max [W; O partial]
        0x201F, // AirPods Max (USB-C) [W]
        0x2027, // AirPods Pro (3rd generation) [O] candidate
        0x2019, // AirPods 4 [A] candidate
        0x201B, // AirPods 4 with Active Noise Cancellation [W]
    ]

    /// Apple's PnP product IDs for Beats models, from the same sources.
    static let beatsProducts: Set<Int> = [
        0x2003, // Powerbeats3 [W, O]
        0x2005, // BeatsX [W, O]
        0x2006, // Beats Solo3 [W, O]
        0x2009, // Beats Studio3 [W; O partial]
        0x200B, // Powerbeats Pro [W; O partial]
        0x200C, // Beats Solo Pro [W]
        0x200D, // Powerbeats (2020) [W]
        0x2010, // Beats Flex [W, O]
        0x2011, // Beats Studio Buds [W]
        0x2012, // Beats Fit Pro [W]
        0x2016, // Beats Studio Buds+ [W]
        0x2017, // Beats Studio Pro [W]
        0x2025, // Beats Solo 4 [W]
    ]

    static func kind(of records: [DeviceIDRecord]) -> DeviceKind {
        // None, or records that disagree: ambiguous.
        guard let record = records.first, Set(records).count == 1 else { return .generic }
        return kind(of: record)
    }

    static func kind(of record: DeviceIDRecord) -> DeviceKind {
        guard record.vendorIDSource == DeviceIDRecord.vendorIDSourceBluetoothSIG,
              record.vendorID == DeviceIDRecord.apple,
              let product = record.productID
        else { return .generic }
        if airPodsProducts.contains(product) { return .airPods(product: product) }
        if beatsProducts.contains(product) { return .beats(product: product) }
        return .generic
    }
}
