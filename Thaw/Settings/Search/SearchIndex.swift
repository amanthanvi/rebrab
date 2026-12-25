//
//  SearchIndex.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

// MARK: - SettingsProperty

/// Links a search entry to the property it represents on a page's settings
/// model, so the drift-guard test can assert every user-facing property has
/// a matching entry.
nonisolated enum SettingsProperty: Hashable {
    case general(String)
    case layout(String)
    case visibility(String)
    case thawBar(String)
    case appearance(String)
    case spaces(String)
    case privacy(String)
    case tools(String)
    case widgets(String)
}

// MARK: - SearchEntry

/// One searchable row in the settings search index.
///
/// Keep the source text for English searches, including titles with extra context
/// such as the Rebrab Bar's "Location" row.
nonisolated struct SearchEntry: Identifiable, Sendable {
    let id: String
    let titleKey: LocalizedStringResource
    let titleText: String
    let descriptionText: String?
    let pane: SettingsNavigationIdentifier
    let sectionKey: LocalizedStringResource?
    let sectionText: String?
    let keywords: [String]
    let property: SettingsProperty?
    /// The row only exists while diagnostic logging is on, so search hides the
    /// entry with the row rather than jumping to nothing.
    var needsDiagnosticLogging = false
    /// The row only exists while the app can read macOS's order table (Tools' Rebuild and Layout backups).
    var needsLayoutTable = false

    var searchFields: SearchFields {
        let title = String(localized: titleKey)
        let aliases = title == titleText ? keywords : [titleText] + keywords
        return SearchFields(title, aliases: aliases, detail: descriptionText)
    }

    var disclosure: AppNavigationState.SettingsDisclosure? {
        switch id {
        case "layout.spacers", "layout.requireOptionForSpacerEdit":
            .layoutSpacers
        // Layout's Options tab.
        case "advanced.menuBarArrangementMode", "advanced.enableAlwaysHiddenSection", "advanced.sectionDividerStyle", "layout.showAllSectionsOnUserDrag",
             "layout.newAppArrival", "layout.iconRefreshInterval",
             "layout.revealRoom", "layout.automaticOverflow", "layout.makeRoomForOverflow",
             "advanced.enableNativeAppHiding",
             "advanced.alwaysUseAppIconForMenuBarItems", "layout.showAppIconsInLayout", "layout.resetMenuBarLayout":
            .layoutOptions
        case "layout.replaceControlCenterItems", "layout.standardAppleItems", "layout.perAppAppleItems", "layout.liveActivities":
            .layoutAppleItems
        case "appearance.shapeFill":
            .appearanceInsideShape
        case "appearance.background":
            .appearanceBehindShape
        default:
            nil
        }
    }
}

nonisolated extension SearchEntry {
    /// Creates an entry whose title and section double as their localization
    /// keys.
    ///
    /// Pass each as a literal so Xcode extracts it into the catalog. Use the
    /// memberwise initializer when the key and matching text differ.
    init(
        id: String,
        title: String.LocalizationValue,
        descriptionText: String?,
        pane: SettingsNavigationIdentifier,
        section: String.LocalizationValue? = nil,
        keywords: [String],
        property: SettingsProperty?,
        needsDiagnosticLogging: Bool = false
    ) {
        let titleResource = LocalizedStringResource(title)
        self.init(
            id: id,
            titleKey: titleResource,
            titleText: titleResource.key,
            descriptionText: descriptionText,
            pane: pane,
            sectionKey: section.map { LocalizedStringResource($0) },
            sectionText: section.map { LocalizedStringResource($0).key },
            keywords: keywords,
            property: property,
            needsDiagnosticLogging: needsDiagnosticLogging
        )
    }
}

// MARK: - SearchIndex

nonisolated enum SearchIndex {
    /// Entries indexed on every supported macOS release.
    @MainActor private static let sharedEntries: [SearchEntry] = paneEntries + generalEntries + revealEntries + advancedEntries
        + toolsEntries + displayEntries + hotkeyEntries + layoutEntries + appearanceEntries + aboutEntries + privacyEntries
        + notchEntries

    /// macOS 27-only settings rows, appended when the sidebar search UI is available.
    private static let platformEntries: [SearchEntry] = [
        SearchEntry(
            id: "advanced.menuBarArrangementMode",
            title: "Item arrangement",
            descriptionText: String(localized: "Let \(Constants.displayName) keep items in your Layout order, or arrange them yourself by ⌘-dragging in the menu bar."),
            pane: .menuBarLayout,
            section: "Sections",
            keywords: ["arrangement", "arrange", "manual", "automatic", "who", "order", "layout"],
            property: .layout("menuBarArrangementMode")
        ),
        SearchEntry(
            id: "layout.automaticOverflow",
            title: "Automatically hide items that don’t fit",
            descriptionText: String(localized: "Move app icons into the Rebrab Bar until there’s room. Your layout stays in order."),
            pane: .menuBarLayout,
            section: "Overflow and previews",
            keywords: ["overflow", "hide", "notch", "room", "automatic"],
            property: .layout("enableMenuBarItemOverflow")
        ),
        SearchEntry(
            id: "layout.makeRoomForOverflow",
            title: "Make room when opening overflow items",
            descriptionText: String(localized: "Temporarily hide other app icons to open an item clear of the notch."),
            pane: .menuBarLayout,
            section: "Overflow and previews",
            keywords: ["overflow", "notch", "placement", "open"],
            property: .layout("makeRoomForOverflow")
        ),
        SearchEntry(
            id: "advanced.alwaysUseAppIconForMenuBarItems",
            title: "Use app icons instead of live previews",
            descriptionText: String(localized: "Show each item's app icon in the Rebrab Bar and Layout instead of a live screenshot."),
            pane: .menuBarLayout,
            section: "Overflow and previews",
            keywords: ["app icon", "live preview", "screenshot", "capture", "overflow", "notch", "advanced layout controls"],
            property: .layout("alwaysUseAppIconForMenuBarItems")
        ),
        SearchEntry(
            id: "layout.showAppIconsInLayout",
            title: "Show app icons beside live previews in Layout",
            descriptionText: String(localized: "A small app icon beside each captured item helps you tell which app it belongs to."),
            pane: .menuBarLayout,
            section: "Overflow and previews",
            keywords: ["badge", "app icon", "owner", "preview", "capture"],
            property: .layout("showAppIconsInLayout")
        ),
        SearchEntry(
            id: "layout.captureHiddenItems",
            title: "Capture hidden items",
            descriptionText: String(localized: "Takes new pictures of your Hidden and Always Hidden items, for example when they show app icons instead."),
            pane: .menuBarLayout,
            section: "Layout",
            keywords: ["capture", "screenshot", "picture", "sync", "images", "hidden", "always hidden", "icons", "app icon"],
            property: nil
        ),
        // Displays › Spaces rows: stored by SpaceMenuBarKeeper rather than a
        // settings property, indexed so the pane's controls are findable.
        SearchEntry(
            id: "spaces.hideInThisSpace",
            title: "Hide the menu bar",
            descriptionText: String(localized: "Hides the system menu bar on every desktop, or shows it again. It is macOS's own auto-hide setting."),
            pane: .displays,
            section: "This Space",
            keywords: ["hide", "space", "menu bar", "desktop", "global", "every space", "everywhere"],
            property: nil
        ),
        SearchEntry(
            id: "spaces.showSpaceIndicator",
            title: "Show the current Space in the menu bar",
            descriptionText: String(localized: "Adds a menu bar item with the name of the Space you're in. Its menu lists the Spaces on each display."),
            pane: .displays,
            section: "Space indicator",
            keywords: ["space", "desktop", "indicator", "current space", "mission control", "number"],
            property: .spaces("showSpaceIndicator")
        ),
    ]

    /// Rows of Spaces that macOS can't do per Space, so the pane doesn't show them (PresentationController.supportsPerSpace) and
    /// search doesn't offer them. Their anchors stay in the pane's source for when it can.
    nonisolated static let perSpaceEntryIDs: Set<String> = [
        "spaces.disableHoverReveal", "spaces.revealStripHeight", "spaces.fullScreenAppearanceEverywhere",
    ]

    private static let perSpaceEntries: [SearchEntry] = [
        SearchEntry(
            id: "spaces.disableHoverReveal",
            title: "Disable hover reveal in this Space",
            descriptionText: String(localized: "Stops a hidden menu bar from sliding down when the pointer reaches the top edge of the screen in this Space."),
            pane: .displays,
            section: "This Space",
            keywords: ["hover", "reveal", "auto show", "space", "top edge"],
            property: nil
        ),
        SearchEntry(
            id: "spaces.revealStripHeight",
            title: "Reveal strip height",
            descriptionText: String(localized: "How tall the invisible strip at the top of the screen is before a hidden menu bar reveals itself."),
            pane: .displays,
            section: "This Space",
            keywords: ["reveal", "strip", "height", "edge", "hidden", "autohide"],
            property: nil
        ),
        SearchEntry(
            id: "spaces.fullScreenAppearanceEverywhere",
            title: "Use the full-screen menu bar appearance everywhere",
            descriptionText: String(localized: "Gives ordinary desktop Spaces the menu bar appearance macOS normally reserves for full-screen apps."),
            pane: .displays,
            section: "All Spaces",
            keywords: ["fullscreen", "appearance", "everywhere", "spaces"],
            property: nil
        ),
    ]

    /// Entries backed by optional features must disappear with their controls.
    static func offers(_ id: String, notch: Bool, notchPermissions: Bool) -> Bool {
        if id == "privacy.notchPermissions" { return notchPermissions }
        if id == "pane.notch" || id.hasPrefix("notch.") || id.hasPrefix("privacy.notchNetwork.") { return notch }
        return true
    }

    /// All searchable settings entries, in pane order.
    ///
    /// Resolved once, since search reads it per keystroke.
    @MainActor static let entries: [SearchEntry] = (sharedEntries + (PresentationController.supportsPerSpace ? perSpaceEntries : []) + platformEntries)
        .filter {
            offers(
                $0.id,
                notch: NotchModuleRegistry.offersSuite,
                notchPermissions: NotchModuleRegistry.offersPermissions
            )
        }

    @MainActor static func entry(withID id: String) -> SearchEntry? {
        entries.first { $0.id == id }
    }

    /// @Published property names that are intentionally absent from the
    /// index because they are deprecated, internal, or currently commented out
    /// of the UI. The drift-guard test allows these.
    static let nonSearchableProperties = Set<SettingsProperty>([
        .general("lastCustomThawIcon"),
        .thawBar("useThawBar"),
        .thawBar("thawBarLocation"),
        // An error channel, not a setting.
        .general("thawIconPersistenceError"),
        // The radius slider shows only under Round screen corners.
        .appearance("screenCornerRadius"),
        // Its switch is on Simple Mode's one page, which has no search.
        .general("simpleModeShowsPreview"),
        // Shown under Section divider style only while Custom is chosen; search finds that.
        .layout("customSectionDividerImage"),
        .layout("customSectionDividerIsTemplate"),
        // Its row is commented out of Layout: the timeout has no effect on macOS 27.
        .layout("menuBarOrderFulfillmentTimeout"),
        // Stored but no longer read: Time Machine and the Input menu get no stand-in (L2).
        .layout("enableTimeMachineTakeover"),
        .layout("enableTextInputTakeover"),
        // Set by Replace Control Center items, indexed under layout.enableModuleStandIns.
        .layout("skippedModuleStandIns"),
        // Experimental toggles with no Settings UI.
        .layout("enableExperimentalOverflowPrevention"),
        .layout("enableTimerTakeover"),
        // Set by Hide items again, indexed under visibility.autoRehide.
        .visibility("rehideStrategy"),
        .visibility("rehideInterval"),
        // Shown under the alerts switch, which search finds.
        .visibility("recordingWatchScreen"),
        .visibility("recordingWatchPlacement"),
        // Under Apps that change settings, which the pane entry finds; the
        // allowed apps are a list, not a setting.
        .privacy("isSettingsURIEnabled"),
        .privacy("whitelistedApps"),
        // Whether the app has reported the switch yet: a loading state, not a setting.
        .privacy("hasSwitchProjection"),
        // Retained for settings links and older preference files. What’s New reads bundled notes.
        .privacy("fetchReleaseNotes"),
        .privacy("showReleaseNotesAfterUpdate"),
    ])

    /// Returns the entries that belong to the given pane.
    @MainActor static func entries(for pane: SettingsNavigationIdentifier) -> [SearchEntry] {
        entries.filter { $0.pane == pane }
    }
}
