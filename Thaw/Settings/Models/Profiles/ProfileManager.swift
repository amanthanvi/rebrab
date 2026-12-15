//
//  ProfileManager.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AsyncAlgorithms
import Cocoa
import Combine
import Foundation
import MenuBarModel
import ThawModuleKit
import ThawUI

@MainActor
@Observable
final class ProfileManager {
    /// loadManifest() fires didSet during construction because only direct init assignments are exempt.
    /// rebuildProfileHotkeys() safely no-ops until appState is wired.
    var profiles: [ProfileMetadata] = [] {
        didSet {
            rebuildProfileHotkeys()
            reconcileDisplayEpisode(displayUUID: nil)
        }
    }

    /// The ID of the currently active profile, or nil.
    var activeProfileID: UUID? {
        didSet {
            launchGate.record?.lastActiveProfileID = activeProfileID
            if let activeProfileID, activeProfileID != applyCoordinator.settingsOwnership?.profileID {
                applyCoordinator.settingsOwnership = nil
                if launchGate.record?.settingsOwnership?.profileID != activeProfileID { launchGate.record?.settingsOwnership = nil }
            }
        }
    }

    /// Keeps the active profile for the next launch and decides the switch at this one.
    let launchGate: ProfileLaunchGate

    /// The last manifest write that failed in a non-throwing path, or nil.
    private(set) var lastManifestError: String?

    /// Returns and clears the pending manifest failure, so the pane that asked
    /// for the change reports it once.
    func takeManifestError() -> String? {
        defer { lastManifestError = nil }
        return lastManifestError
    }

    let diagLog = DiagLog(category: "ProfileManager")
    let encoder: JSONEncoder
    let decoder: JSONDecoder
    private let profilesDirectory: URL
    let manifestURL: URL
    @ObservationIgnored private(set) var manifestLoadError: Error?
    weak var appState: AppState?
    private var cancellables = Set<AnyCancellable>()
    /// Tracks the last seen active Space key for auto-switch debouncing.
    var lastActiveSpaceKey: String?
    /// Whether a Focus Filter profile is currently applied.
    var focusFilterActive = false
    /// Reads the system's Focus filter state; tests replace it.
    @ObservationIgnored var focusFilterSignal = FocusFilterSignal.system
    /// The profile a Focus switched away from (PRF-007); loaded in performSetup, so only in the app process.
    @ObservationIgnored let focusSessions: FocusSessionStore
    /// Where the menu bar is: the active Space's key and the display's UUID. Tests replace it.
    @ObservationIgnored var place: @MainActor () -> (spaceKey: String?, displayUUID: String?) = {
        (SpaceInfo.activeSpace().persistentKey, Bridging.getActiveMenuBarDisplayUUID())
    }
    /// A launch under a Focus repeats the filter's own perform, whose notification the notch and the triggers module
    /// hear too. Tests replace it.
    @ObservationIgnored var announceFocusAtLaunch: @MainActor () async -> Void = { _ = try? await ThawFocusFilter.current.perform() }
    let applyCoordinator = ProfileApplyCoordinator()
    var layoutTask: Task<ProfileApplyResult, Never>? { applyCoordinator.task }
    var layoutTaskProfileID: UUID? { applyCoordinator.pendingProfileID }

    /// Hotkeys for switching to each profile, keyed by profile ID.
    var profileHotkeys: [UUID: Hotkey] = [:]
    /// Maps Hotkey identity to profile ID for the perform() lookup.
    var hotkeyProfileMap: [ObjectIdentifier: UUID] = [:]

    /// - Parameter profilesDirectory: Profile and manifest directory; defaults to directoryOverride, then Application Support. Tests use temporary directories to protect user profiles.
    init(profilesDirectory: URL? = nil, launchRecord: ProfileLaunchApply.Record? = nil, focusSessionRecord: FocusSessionStore.Record? = nil) {
        let ownsApplyState = (profilesDirectory ?? Self.directoryOverride) == nil && !SettingsProcessApp.isRequested
        launchGate = ProfileLaunchGate(record: launchRecord ?? (ownsApplyState ? ProfileLaunchApply.Record() : nil))
        focusSessions = FocusSessionStore(record: focusSessionRecord ?? (ownsApplyState ? FocusSessionStore.Record() : nil))
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        decoder = dec

        if let profilesDirectory = profilesDirectory ?? Self.directoryOverride {
            self.profilesDirectory = profilesDirectory
        } else {
            // The search API is documented to return a URL but nothing
            // enforces it; derive the same directory from the home URL.
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first
                ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.profilesDirectory = appSupport
                .appendingPathComponent("Rebrab/Profiles", isDirectory: true)
        }
        manifestURL = self.profilesDirectory
            .appendingPathComponent("profiles.json")

        ProfileManifestLocation.ensureDirectoryExists(self.profilesDirectory, log: diagLog)
        loadManifest()
    }

    /// Apply the current display's associated profile only after the menu bar settles.
    func performSetup(with appState: AppState) {
        recoverLegacyNotchMetadata()
        self.appState = appState
        rebuildProfileHotkeys()

        // Debounce beyond the Space animation so rapid swipes apply only the final profile.
        let spaceSwitchTask = appState.spaceChanges.activeSpaceTask(debounce: .seconds(0.75)) { [weak self] _ in
            await self?.checkSpaceAndAutoSwitch()
        }
        // A new Space publishes its key only once the list is re-read.
        let spaceListTask = Task { [weak self, directory = appState.spaceDirectory] in
            for await _ in Observations({ directory.spaces }).dropFirst() {
                await self?.checkSpaceAndAutoSwitch()
            }
        }
        cancellables.insert(AnyCancellable { spaceSwitchTask.cancel(); spaceListTask.cancel() })

        // Any process can post these, so both only wake the check against the system's Focus filter state.
        let center = DistributedNotificationCenter.default()
        center.publisher(for: Notification.Name("com.amanthanvi.rebrab.focusFilterActivated"))
            .merge(with: center.publisher(for: Notification.Name("com.amanthanvi.rebrab.focusFilterDeactivated")))
            .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { [weak self] in
                    await self?.handleFocusFilterSignal()
                }
            }
            .store(in: &cancellables)

        focusSessions.load()
        Task { [weak self] in await self?.applyStartupProfile() }
    }

    /// Without a Focus profile, the current Space's profile wins over the display's.
    func applyProfileForSpaceOrDisplay() async {
        let place = place()
        reconcileDisplayEpisode(displayUUID: place.displayUUID)
        lastActiveSpaceKey = place.spaceKey
        switch AutomaticProfileChoice.choose(spaceKey: place.spaceKey, spaceHasProfile: { profile(forSpaceKey: $0) != nil }, displayUUID: place.displayUUID) {
        case let .space(key): await applyProfileForSpace(key: key)
        case let .display(uuid): await applyProfileForDisplay(uuid: uuid)
        case .none: break
        }
    }

    // MARK: - Private Helpers

    private func loadManifest() {
        do {
            let data = try Data(contentsOf: manifestURL)
            profiles = try decoder.decode([ProfileMetadata].self, from: data)
        } catch {
            if ProfileManifestLocation.isFirstRun(after: error, manifest: manifestURL) { return }
            manifestLoadError = error
            diagLog.error("Failed to load profiles manifest: \(error)")
        }
    }

    func requireWritableManifest() throws {
        if let manifestLoadError { throw manifestLoadError }
    }

    /// Throw manifest failures so profile edits cannot appear saved in the pane but disappear on relaunch.
    func saveManifest() throws {
        try requireWritableManifest()
        let data = try encoder.encode(profiles)
        try data.write(to: manifestURL, options: .atomic)
    }

    /// Binding-driven association setters cannot throw; expose save failures through lastManifestError for the pane.
    func persistManifest() {
        do {
            try saveManifest()
        } catch {
            diagLog.error("Failed to save profiles manifest: \(error)")
            lastManifestError = error.localizedDescription
        }
    }

    func profileURL(for id: UUID) -> URL {
        profilesDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Public API

    /// Saves the content as a new named profile.
    ///
    /// - Returns: The identifier of the newly created profile.
    @discardableResult
    func saveProfile(name: String, content: ProfileContent) throws -> UUID {
        try requireWritableManifest()
        let profile = Profile(name: name, content: content)

        let data = try encoder.encode(profile)
        try data.write(to: profileURL(for: profile.id), options: .atomic)

        profiles.append(profile.metadata)
        try saveManifest()

        return profile.id
    }

    func loadProfile(id: UUID) throws -> Profile {
        let url = profileURL(for: id)
        let data = try Data(contentsOf: url)
        return try decoder.decode(Profile.self, from: data)
    }

    func deleteProfile(id: UUID) throws {
        try requireWritableManifest()
        let url = profileURL(for: id)
        try ProfileDeletion.removeFile(at: url, isListed: profiles.contains { $0.id == id })
        profiles.removeAll { $0.id == id }
        try saveManifest()
    }

    /// Undo restores the same identity and manifest position, not a copy.
    /// Reclaim display and Space associations by clearing competing owners, as association setters do.
    func restoreProfile(
        _ profile: Profile,
        metadata: ProfileMetadata,
        at index: Int,
        wasActive: Bool
    ) throws {
        try requireWritableManifest()
        let data = try encoder.encode(profile)
        try data.write(to: profileURL(for: metadata.id), options: .atomic)

        if let displayUUID = metadata.associatedDisplayUUID {
            for i in profiles.indices where profiles[i].associatedDisplayUUID == displayUUID {
                profiles[i].associatedDisplayUUID = nil
                profiles[i].associatedDisplayName = nil
            }
        }
        if let spaceKey = metadata.associatedSpaceKey {
            for i in profiles.indices where profiles[i].associatedSpaceKey == spaceKey {
                profiles[i].associatedSpaceKey = nil
                profiles[i].associatedSpaceName = nil
            }
        }

        if let existing = profiles.firstIndex(where: { $0.id == metadata.id }) {
            profiles[existing] = metadata
        } else {
            profiles.insert(metadata, at: index.clamped(min: 0, max: profiles.count))
        }
        try saveManifest()

        if wasActive {
            activeProfileID = metadata.id
        }
    }

    /// Saves a profile to disk and updates the manifest, without applying it; reverting a saved copy
    /// must not rearrange the live bar.
    func replaceProfile(_ profile: Profile) throws {
        try requireWritableManifest()
        let data = try encoder.encode(profile)
        try data.write(to: profileURL(for: profile.id), options: .atomic)
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index].refresh(from: profile)
        }
        try saveManifest()
    }

    func renameProfile(id: UUID, to newName: String) throws {
        try requireWritableManifest()
        var profile = try loadProfile(id: id)
        profile = Profile(
            id: profile.id,
            name: newName,
            createdAt: profile.createdAt,
            modifiedAt: Date(),
            content: profile.content
        )

        let data = try encoder.encode(profile)
        try data.write(to: profileURL(for: id), options: .atomic)

        if let index = profiles.firstIndex(where: { $0.id == id }) {
            var updated = profiles[index]
            updated.name = newName
            updated.modifiedAt = profile.modifiedAt
            profiles[index] = updated
        }
        try saveManifest()
    }

    /// Duplicates an existing profile with a new name.
    func duplicateProfile(id: UUID, newName: String) throws {
        try requireWritableManifest()
        let original = try loadProfile(id: id).withCurrentScripts(moduleDefaults: .scriptsModule)
        let duplicate = Profile(
            name: newName,
            content: original.content
        )

        let data = try encoder.encode(duplicate)
        try data.write(to: profileURL(for: duplicate.id), options: .atomic)

        let source = profiles.first { $0.id == id }
        var metadata = duplicate.metadata
        metadata.keepsLayoutChangesSetting = source?.keepsLayoutChangesSetting
        metadata.reappliesAtLaunchSetting = source?.reappliesAtLaunchSetting
        profiles.append(metadata)
        try saveManifest()
    }

    /// Exports a profile to a file, including display associations.
    func exportProfile(id: UUID, to url: URL) throws {
        let entry = try ProfileExportBuilder.entry(for: loadProfile(id: id), meta: profiles.first { $0.id == id })
        let bundle = ProfileExportBundle(entries: [entry])
        let data = try encoder.encode(bundle)
        try data.write(to: url, options: .atomic)
    }

    /// Overwrites an existing profile with the current app state,
    /// keeping its id, name, display association, creation date, and script hooks.
    func updateProfileWithCurrentState(id: UUID, appState: AppState) throws {
        try requireWritableManifest()
        guard let old = profiles.first(where: { $0.id == id }) else { return }

        // Script hooks are the profile's own, not part of the app state being captured.
        var content = try capturedContent(from: appState)
        let existing = try loadProfile(id: id)
        content.menuBarLayout.itemGroups = content.menuBarLayout.itemGroups ?? existing.menuBarLayout.itemGroups
        keepOwnParts(of: existing, in: &content, appState: appState)
        let updated = Profile(id: id, name: old.name, createdAt: old.createdAt, modifiedAt: Date(), content: content)

        let data = try encoder.encode(updated)
        try data.write(to: profileURL(for: id), options: .atomic)

        if let index = profiles.firstIndex(where: { $0.id == id }) {
            profiles[index].modifiedAt = updated.modifiedAt
        }
        try saveManifest()

        // Rearm the active layout cache without moving items so New Items placement uses the newly saved order.
        rearmActiveLayoutIfNeeded(
            updatedID: id,
            scope: .all,
            layout: content.menuBarLayout,
            itemManager: appState.itemManager
        )
    }

    // MARK: - Capture Helpers

    /// Everything a profile captures from the running app, with menuBarLayout as its layout (capturedContent(from:) reads it
    /// from the bar). The one list of captured fields, so every kind of update saves the same ones.
    func capturedContent(from appState: AppState, menuBarLayout: MenuBarLayoutSnapshot) -> ProfileContent {
        ProfileContent(
            generalSettings: GeneralSettingsSnapshot.capture(from: appState.settings),
            advancedSettings: AdvancedSettingsSnapshot.capture(from: appState.settings),
            hotkeys: HotkeyBindingStore.actions.rawBindings(),
            hotkeyActions: ProfileHotkeyMerge.currentActions,
            displayConfigurations: appState.settings.displaySettings.configurations,
            globalDisplayConfiguration: appState.settings.displaySettings.globalConfiguration,
            confirmSpacingRelaunch: appState.settings.displaySettings.confirmSpacingRelaunch,
            unconfirmedSpacingProfileScope: appState.settings.displaySettings.unconfirmedSpacingProfileScope,
            spacingApplyMode: appState.settings.displaySettings.spacingApplyMode,
            appearanceConfiguration: appState.appearanceManager.configuration,
            menuBarLayout: menuBarLayout
        )
    }

    /// Share profile capture with preview diffs so closed apps and transient widgets do not produce promised but unapplied moves.
    func currentLayoutSnapshot(from appState: AppState) throws -> MenuBarLayoutSnapshot {
        try captureCurrentLayout(
            from: appState.itemManager,
            groups: appState.itemGroupManager.readableSnapshot
        )
    }

    /// Depend only on the item manager and defaults so capture and rearm tests need no AppState. Throws
    /// ProfileCaptureError.barUnreadable when the cache can't stand for the bar (no Accessibility, or no steady read).
    func captureCurrentLayout(
        from itemManager: MenuBarItemManager,
        groups: MenuBarItemGroupSet?
    ) throws -> MenuBarLayoutSnapshot {
        try itemManager.requireReadableBar()
        let computedItemOrder = itemManager.computeSectionOrder(from: itemManager.layoutListing())
        let persistedSectionOrder = itemManager.defaultsStore.dictionary(
            forKey: SavedSectionOrderDefaults.key
        ) as? [String: [String]] ?? [:]

        // An empty cache without a display ID is not meaningful; preserve mirrored assignments rather than erase the profile.
        let itemOrder: [String: [String]] = if computedItemOrder.isEmpty,
                                               itemManager.itemDisplayID == nil,
                                               !persistedSectionOrder.isEmpty
        {
            persistedSectionOrder
        } else {
            computedItemOrder
        }
        // macOS 27 membership lives in the section controller; mirror curated cache order for complete visible/hidden profile snapshots.
        let savedSectionOrder: [String: [String]] = itemOrder
        let pinnedHiddenBundleIDs = itemManager.defaultsStore.array(
            forKey: "MenuBarItemManager.pinnedHiddenBundleIDs"
        ) as? [String] ?? []
        let pinnedAlwaysHiddenBundleIDs = itemManager.defaultsStore.array(
            forKey: "MenuBarItemManager.pinnedAlwaysHiddenBundleIDs"
        ) as? [String] ?? []
        let customNames = Defaults.dictionary(
            forKey: .menuBarItemCustomNames
        ) as? [String: String] ?? [:]
        let itemHotkeys = HotkeyBindingStore.items.rawBindings()

        // Apply requires itemOrder and savedSectionOrder to agree; computeSectionOrder preserves closed apps and filters transient widgets.
        // Direct cache iteration would route closed saved apps through unmanaged placement instead of their saved section.
        var itemSectionMap = [String: String]()
        for (sectionKey, uids) in itemOrder {
            for uid in uids {
                itemSectionMap[uid] = sectionKey
            }
        }

        return MenuBarLayoutSnapshot(
            savedSectionOrder: savedSectionOrder,
            pinnedHiddenBundleIDs: pinnedHiddenBundleIDs,
            pinnedAlwaysHiddenBundleIDs: pinnedAlwaysHiddenBundleIDs,
            customNames: customNames,
            itemSectionMap: itemSectionMap,
            itemOrder: itemOrder,
            newItemsPlacement: itemManager.newItemsPlacement,
            itemHotkeys: itemHotkeys,
            itemGroups: groups
        )
    }

    /// Applies the current configuration (settings, hotkeys, appearance) to a profile, keeping its layout and script hooks.
    private func applyCurrentConfiguration(to profile: inout Profile, from appState: AppState) {
        var content = capturedContent(from: appState, menuBarLayout: profile.menuBarLayout)
        keepOwnParts(of: profile, in: &content, appState: appState)
        profile = Profile(id: profile.id, name: profile.name, createdAt: profile.createdAt, modifiedAt: profile.modifiedAt, content: content)
    }

    // MARK: - Scoped Updates

    /// What parts of a profile to update.
    enum ProfileUpdateScope: String, Codable {
        case all
        case layoutOnly
        case configurationOnly
    }

    /// Rearm only fresh layout updates to the active profile; configuration-only or inactive edits must not touch live layout state.
    /// Otherwise New Items placement would use stale cached order until manual reapply.
    static nonisolated func shouldRearmActiveLayout(
        updatedID: UUID,
        activeID: UUID?,
        scope: ProfileUpdateScope
    ) -> Bool {
        guard updatedID == activeID else { return false }
        switch scope {
        case .all, .layoutOnly:
            return true
        case .configurationOnly:
            return false
        }
    }

    /// Updates a profile with only the specified scope of current state.
    func updateProfile(id: UUID, scope: ProfileUpdateScope, appState: AppState) throws {
        switch scope {
        case .all:
            try updateProfileWithCurrentState(id: id, appState: appState)
        case .layoutOnly:
            try updateProfileLayout(
                id: id,
                itemManager: appState.itemManager,
                groups: appState.itemGroupManager.readableSnapshot
            )
        case .configurationOnly:
            try updateProfileConfiguration(id: id, appState: appState)
        }
    }

    /// Narrow the dependency to the item manager so integration tests can update layout through an injected directory without AppState.
    func updateProfileLayout(
        id: UUID,
        itemManager: MenuBarItemManager,
        groups: MenuBarItemGroupSet? = nil,
        preservesItemShortcuts: Bool = false
    ) throws {
        var profile = try loadProfile(id: id)
        // Preserve existing groups when no fresh snapshot is supplied; defaulting to none would silently erase them.
        var layout = try captureCurrentLayout(
            from: itemManager,
            groups: groups ?? profile.menuBarLayout.itemGroups
        )
        if preservesItemShortcuts { layout.itemHotkeys = profile.menuBarLayout.itemHotkeys }
        profile.menuBarLayout = layout
        profile.modifiedAt = Date()
        try replaceProfile(profile)
        rearmActiveLayoutIfNeeded(updatedID: id, scope: .layoutOnly, layout: layout, itemManager: itemManager)
    }

    /// Sync the active profile's cached spec after fresh layout capture so New Items placement uses it without reapply.
    /// The captured layout already matches the bar; move nothing and no-op for inactive profiles.
    private func rearmActiveLayoutIfNeeded(
        updatedID: UUID,
        scope: ProfileUpdateScope,
        layout: MenuBarLayoutSnapshot,
        itemManager: MenuBarItemManager
    ) {
        guard Self.shouldRearmActiveLayout(
            updatedID: updatedID,
            activeID: activeProfileID,
            scope: scope
        ) else { return }
        itemManager.rearmActiveProfileLayout(
            pinnedHidden: Set(layout.pinnedHiddenBundleIDs),
            pinnedAlwaysHidden: Set(layout.pinnedAlwaysHiddenBundleIDs),
            sectionOrder: layout.savedSectionOrder,
            itemSectionMap: layout.itemSectionMap ?? [:],
            itemOrder: layout.itemOrder ?? [:]
        )
    }

    /// Updates only the configuration (settings, hotkeys, appearance) of an existing profile.
    private func updateProfileConfiguration(id: UUID, appState: AppState) throws {
        var profile = try loadProfile(id: id)
        applyCurrentConfiguration(to: &profile, from: appState)
        profile.modifiedAt = Date()
        try replaceProfile(profile)
    }

    /// Broadcast spacing to every profile's display entry, creating missing entries from the global template.
    /// DisplaySettingsPane uses this to prevent the next profile reapply from reverting confirmed spacing.
    func updateAllProfilesItemSpacingOffset(displayUUID: String, offset: Double) throws {
        try requireWritableManifest()
        let now = Date()
        var pending: [Profile] = []
        pending.reserveCapacity(profiles.count)
        for meta in profiles {
            var profile = try loadProfile(id: meta.id)
            let base = profile.displayConfigurations[displayUUID] ?? profile.globalDisplayConfiguration
            profile.displayConfigurations[displayUUID] = base.withItemSpacingOffset(offset)
            profile.modifiedAt = now
            pending.append(profile)
        }
        for profile in pending {
            let data = try encoder.encode(profile)
            try data.write(to: profileURL(for: profile.id), options: .atomic)
        }
        for profile in pending {
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[index].modifiedAt = profile.modifiedAt
            }
        }
        try saveManifest()
    }

    /// Broadcast global configuration and optionally every display entry so profile reapply cannot revert it.
    /// Load all profiles before writing and update the manifest once, as in spacing broadcasts, to limit partial-update failures.
    func updateAllProfilesGlobalConfiguration(
        _ config: DisplayThawBarConfiguration,
        propagateToDisplays: Bool
    ) throws {
        try requireWritableManifest()
        let now = Date()
        var pending: [Profile] = []
        pending.reserveCapacity(profiles.count)
        for meta in profiles {
            var profile = try loadProfile(id: meta.id)
            profile.globalDisplayConfiguration = config
            if propagateToDisplays {
                for uuid in profile.displayConfigurations.keys {
                    profile.displayConfigurations[uuid] = config
                }
            }
            profile.modifiedAt = now
            pending.append(profile)
        }
        for profile in pending {
            let data = try encoder.encode(profile)
            try data.write(to: profileURL(for: profile.id), options: .atomic)
        }
        for profile in pending {
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[index].modifiedAt = profile.modifiedAt
            }
        }
        try saveManifest()
    }

    /// Exports all profiles as one JSON file, with the names of any that couldn't be read.
    func exportAllProfiles() -> (json: String?, unreadableNames: [String]) {
        let all = ProfileExportBuilder.all(profiles, load: loadProfile(id:))
        return ((try? encoder.encode(all.bundle)).flatMap { String(data: $0, encoding: .utf8) }, all.unreadableNames)
    }

    // MARK: - Space Association

    /// Enforce unique Space ownership and cache the display label.
    func setAssociatedSpace(key: String?, spaceName: String? = nil, forProfileID profileID: UUID) {
        ProfileAssociations.assignSpace(key, name: spaceName, to: profileID, in: &profiles)
        persistManifest()
    }

    /// Returns the profile associated with the given Space key, if any.
    func profile(forSpaceKey key: String) -> ProfileMetadata? {
        profiles.first { $0.associatedSpaceKey == key }
    }

    // MARK: - Display Association

    /// Enforce unique display ownership and retain its name for disconnected displays.
    func setAssociatedDisplay(uuid: String?, displayName: String? = nil, forProfileID profileID: UUID) {
        ProfileAssociations.assignDisplay(uuid, name: displayName, to: profileID, in: &profiles)
        persistManifest()
    }

    // MARK: - Layout Behavior

    /// Sets whether the profile keeps layout changes and whether it applies
    /// again at launch. A nil argument leaves that switch as it is.
    func setLayoutBehavior(keepsChanges: Bool? = nil, reappliesAtLaunch: Bool? = nil, forProfileID profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let keepsChanges {
            profiles[index].keepsLayoutChangesSetting = keepsChanges
        }
        if let reappliesAtLaunch {
            profiles[index].reappliesAtLaunchSetting = reappliesAtLaunch
        }
        persistManifest()
    }

    // MARK: - Auto-Switch

    /// Already-active guards make switches between Spaces sharing a profile no-ops.
    func checkSpaceAndAutoSwitch() async {
        guard let key = place().spaceKey else {
            // Mid-animation Spaces may not have published keys yet; leave the bar unchanged until a later switch resolves.
            diagLog.debug("Space auto-switch: active Space has no persistent key yet")
            return
        }
        guard key != lastActiveSpaceKey else { return }
        lastActiveSpaceKey = key
        applyCoordinator.endCondition(.space)

        // Focus outranks a Space switch, same as it outranks a display one.
        guard !focusFilterActive else { return }

        await applyProfileForSpace(key: key)
    }

    /// Applies the profile associated with the given display UUID, if any.
    private func applyProfileForDisplay(uuid: String) async {
        // Profiles switch on their own only while they are on.
        guard ProfilesFeature.isOnInDefaults else { return }
        guard let meta = profiles.first(where: { $0.associatedDisplayUUID == uuid }), meta.id != activeProfileID, let appState else { return }
        switchAutomatically(to: meta, on: appState, trigger: uuid, source: .display, relaunchesApps: false)
    }

    /// Applies the profile associated with the given Space key, if any.
    private func applyProfileForSpace(key: String) async {
        guard ProfilesFeature.isOnInDefaults else { return }
        guard let meta = profile(forSpaceKey: key), meta.id != activeProfileID, let appState else { return }
        switchAutomatically(to: meta, on: appState, trigger: key, source: .space)
    }
}
