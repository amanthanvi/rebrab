//
//  NotchModuleRegistry.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchAgents
import NotchAudio
import NotchCalendar
import NotchClipboard
import NotchCoreUI
import NotchNowPlaying
import NotchShelf
import NotchWeather
import SwiftUI
import ThawModuleKit

/// One module the app ships: its type, which carries its stored ID, hosts, acknowledgement and
/// whether it takes drops without anything being made, the words Settings shows, and how to make
/// it. Making a module starts nothing; see NotchModule.
nonisolated struct NotchModuleEntry: @MainActor Identifiable, Sendable {
    let type: any (NotchModule & SendableMetatype).Type
    let name: LocalizedStringResource
    let summary: LocalizedStringResource
    let systemImage: String
    /// Whether the module's slice has landed. Release builds list only landed modules; Debug
    /// lists every stub too, so the shell can be tested with them.
    let hasLanded: Bool
    /// The rows in Privacy that describe this module, including permissions it only reads.
    let permissionRows: Set<NotchPermissionKind>
    let make: @MainActor () -> any NotchModule
    private let customID: ModuleID?

    @MainActor var id: ModuleID { customID ?? type.moduleID }

    /// The ID is the type's unless given, as tests do for stand-in modules sharing one type.
    init(
        type: any (NotchModule & SendableMetatype).Type,
        name: LocalizedStringResource,
        summary: LocalizedStringResource,
        systemImage: String,
        hasLanded: Bool,
        permissionRows: Set<NotchPermissionKind> = [],
        make: @escaping @MainActor () -> any NotchModule,
        id: ModuleID? = nil
    ) {
        self.type = type
        self.name = name
        self.summary = summary
        self.systemImage = systemImage
        self.hasLanded = hasLanded
        self.permissionRows = permissionRows
        self.make = make
        customID = id
    }
}

/// Every notch module in the app, in their default order. A module slice fills in its own
/// package; the entry here stays as it is.
nonisolated struct NotchModuleRegistry: Sendable {
    static let all: [NotchModuleEntry] = [
        NotchModuleEntry(
            type: NowPlayingModule.self,
            name: "Now Playing",
            summary: "Playback controls, artwork and a scrubber. Online cover lookup is optional and off by default.",
            systemImage: "music.note",
            hasLanded: NowPlayingReport.hasLanded,
            permissionRows: [.automation],
            make: {
                NowPlayingModule(
                    codeCheck: NowPlayingAdapterCheck.forThisApp(),
                    scripted: NowPlayingAppleEvents(),
                    forcesAdapterGiveUp: TestingLaunchOptions.forcesNowPlayingGiveUp,
                    fixture: TestingLaunchOptions.nowPlayingFixture
                )
            }
        ),
        NotchModuleEntry(
            type: AudioOutputModule.self,
            name: "Audio Output",
            summary: "Switch speakers and headphones, and set the volume.",
            systemImage: "hifispeaker",
            hasLanded: true,
            make: { AudioOutputModule() }
        ),
        NotchModuleEntry(
            type: HUDModule.self,
            name: "HUDs and AirPods",
            summary: "Volume and brightness in the notch, and AirPods, Bluetooth device and Mac battery banners.",
            systemImage: "speaker.wave.2",
            hasLanded: true,
            permissionRows: [.inputMonitoring, .bluetooth],
            make: { HUDModule() }
        ),
        NotchModuleEntry(
            type: WeatherModule.self,
            name: "Weather",
            summary: "The forecast and forecast-based alerts, from Open-Meteo. It stays off the network until you allow it in Privacy.",
            systemImage: "cloud.sun",
            hasLanded: true,
            permissionRows: [.location],
            make: { WeatherModule() }
        ),
        NotchModuleEntry(
            type: CalendarModule.self,
            name: "Calendar",
            summary: "Your next events, with a Join button for video calls. Switching it on asks for full access to your calendars.",
            systemImage: "calendar",
            hasLanded: true,
            permissionRows: [.calendars],
            make: { CalendarModule() }
        ),
        NotchModuleEntry(
            type: ClipboardModule.self,
            name: "Clipboard History",
            summary: "Save selected kinds of copies in encrypted history on this Mac. Recording requires a separate choice.",
            systemImage: "doc.on.clipboard",
            hasLanded: true,
            permissionRows: [.pasteboard, .accessibility],
            make: { ClipboardModule() }
        ),
        NotchModuleEntry(
            type: ShelfModule.self,
            name: "Shelf",
            summary: "Drop files on the notch to keep them close, or AirDrop them.",
            systemImage: "tray",
            hasLanded: true,
            make: { ShelfModule(launchFiles: TestingLaunchOptions.shelfLaunchFiles) }
        ),
        NotchModuleEntry(
            type: AgentsModule.self,
            name: "Agents",
            summary: "Codex and Claude Code sessions: working, waiting for you, or done.",
            systemImage: "sparkles",
            hasLanded: true,
            make: { AgentsModule(host: Self.agentsHost()) }
        ),
    ]

    /// Only the primary process can own the local socket or manage installed hooks.
    @MainActor static func agentsHost() -> AgentsHost {
        AgentsHost(mayListen: SingleInstanceGuard.holdsInstanceLock && !TestHosting.isActive(environment: ProcessInfo.processInfo.environment))
    }

    /// Settings search reads this same inventory off the main actor. No module is created.
    static let current = NotchModuleRegistry(debug: UnderTheNotchRules.isDebugBuild)
    static var offered: [NotchModuleEntry] { current.modules }
    static var offersSuite: Bool { current.isAvailable }
    static var offersPermissions: Bool { !current.permissions.isEmpty }

    let modules: [NotchModuleEntry]
    let underTheNotch: Bool
    var isAvailable: Bool { underTheNotch || !modules.isEmpty }

    var permissions: Set<NotchPermissionKind> {
        var kinds = Set(modules.flatMap(\.permissionRows))
        if underTheNotch { kinds.insert(.screenRecording) }
        return kinds
    }

    init(debug: Bool) {
        modules = debug ? Self.all : Self.all.filter(\.hasLanded)
        underTheNotch = UnderTheNotchRules.pageOffered(debug: debug, landed: UnderTheNotchRules.pageHasLanded)
    }

    init(modules: [NotchModuleEntry], underTheNotch: Bool) {
        self.modules = modules
        self.underTheNotch = underTheNotch
    }

    @MainActor static func entry(_ id: ModuleID) -> NotchModuleEntry? {
        offered.first { $0.id == id }
    }

    /// The user's order, with any module it doesn't name after it in the default order.
    @MainActor static func ordered(by order: [ModuleID]) -> [ModuleID] {
        let known = Set(offered.map(\.id))
        var seen = Set<ModuleID>()
        let listed = order.filter { known.contains($0) && seen.insert($0).inserted }
        return listed + offered.map(\.id).filter { !seen.contains($0) }
    }
}
