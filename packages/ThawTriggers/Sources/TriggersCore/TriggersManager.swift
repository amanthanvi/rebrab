//
//  TriggersManager.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation
import ThawModuleKit

/// The triggers the Triggers window edits and the engine runs: saves them, keeps the sources running that
/// the enabled ones need, and asks for a permission only when a trigger that needs it is saved.
@MainActor
@Observable
public final class TriggersManager {
    public private(set) var triggers: [Trigger] = []
    public private(set) var statuses: [UUID: TriggerStatus] = [:]
    /// The trigger whose profile is in force and can be ended now (endProfileOverride).
    public private(set) var profileOverrideOwner: UUID?
    /// The latest readings, for the editor to show what each condition sees now.
    public private(set) var environment = TriggerEnvironment()
    public private(set) var canEdit = true
    /// The switch above every trigger. Off, none of them watches or acts.
    public private(set) var areTriggersOn = true
    /// The profile to switch to when all triggers are switched off, if the user chose one.
    public private(set) var offProfile: ProfileChoice?
    /// The last few things that happened, newest first.
    public internal(set) var events: [TriggerEvent] = []
    public var errorMessage: String?
    public internal(set) var isPausedForZen = false
    public internal(set) var waitingForHost = false
    @ObservationIgnored var channel: TriggerSync?
    @ObservationIgnored let controls = TriggerControls()
    @ObservationIgnored public var sendControls: ((TriggerPauseWire, TriggerControlState) -> Void)?
    public internal(set) var runChoices: [TriggerRunChoice] = []

    /// A profile picked in the window, by the identity Rebrab knows it by.
    public struct ProfileChoice: Codable, Equatable, Sendable {
        public var id: UUID
        public var name: String

        public init(id: UUID, name: String) {
            self.id = id
            self.name = name
        }
    }

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let triggerStore: TriggerStore
    static let switchKey = "TriggersAreOnV1"
    static let offProfileKey = "TriggersOffProfileV1"
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored var engine: TriggerEngine?
    @ObservationIgnored private var sources: (any TriggerSources)?
    @ObservationIgnored private var needs = SourceNeeds()
    @ObservationIgnored var clockLook = ClockLook()
    @ObservationIgnored private var wantsItems: (() -> Void)?
    @ObservationIgnored private var activeAppTriggers: Set<UUID> = []
    @ObservationIgnored var previewKinds: Set<TriggerSourceKind> = []

    public init(store: UserDefaults = .standard, now: @escaping () -> Date = { .now }) {
        self.store = store
        self.now = now
        triggerStore = TriggerStore(store: store)
        areTriggersOn = store.object(forKey: Self.switchKey) as? Bool ?? true
        offProfile = store.data(forKey: Self.offProfileKey).flatMap { try? JSONDecoder().decode(ProfileChoice.self, from: $0) }
        switch triggerStore.load() {
        case let .triggers(loaded): triggers = loaded
        // The window says so in its own section, with the reset button.
        case .unreadable: canEdit = false
        }
    }

    // MARK: Running

    /// `wantsItems` is called when a trigger starts that shows an app's items, so the list of items is fresh.
    /// With `awaitsProfileReport` no trigger switches profile until ``profileDidChange(to:)`` or
    /// ``stopWaitingForProfile()`` says which profile is active, or that none will be named, so there is something to switch back to.
    public func start(
        sources: any TriggerSources,
        outputs: TriggerOutputs,
        clock: TriggerClock = .live,
        awaitsProfileReport: Bool = false,
        synchronize: SyncSender? = nil,
        wantsItems: (() -> Void)? = nil
    ) {
        stop()
        channel = synchronize.map(TriggerSync.init)
        self.sources = sources
        self.wantsItems = wantsItems
        let engine = TriggerEngine(
            outputs: outputs,
            clock: clock,
            environment: TriggerEnvironment(now: now()),
            awaitingProfileReport: awaitsProfileReport,
            savedSession: awaitsProfileReport && synchronize == nil ? triggerStore.loadSession() : nil,
            requiresPauseSync: synchronize != nil
        )
        engine.onChange = { [weak self] in self?.engineChanged() }
        engine.onSessionChange = { [triggerStore] in triggerStore.saveSession($0) }
        self.engine = engine
        if synchronize == nil {
            sources.report = { [weak self] change in self?.apply(change, generation: nil) }
            sources.refreshPermissions()
        }
        engine.setTriggers(runningTriggers)
        reconfigureSources()
    }

    /// Stops watching and lets go of every hold. A synchronized module needs to prepare its
    /// restore before stopping. Only the standalone engine can retry from a saved session.
    public func stop(restoringProfile: Bool = true) {
        engine?.onChange = nil
        // The record stays, so a restore that never reaches Rebrab, as when it is quitting, is tried again at
        // the next start. It is stamped, and a start long after the stamp takes the switch to be settled, so
        // a profile you pick later is never undone by it.
        engine?.onSessionChange = nil
        // Stamped only if a restore was asked for, so that asking is what a later start may retry.
        let askedToRestore = engine?.stop(restoreProfile: restoringProfile) ?? false
        if askedToRestore, var record = triggerStore.loadSession() {
            record.restoreRequestedAt = now()
            triggerStore.saveSession(record)
        }
        engine = nil
        controls.reset()
        runChoices = []
        channel = nil
        profileOverrideOwner = nil
        isPausedForZen = false
        waitingForHost = false
        sources?.report = nil
        sources?.configure(SourceNeeds())
        sources = nil
        needs = SourceNeeds()
        clockLook.forget()
        previewKinds = []
        statuses = [:]
        events = []
        activeAppTriggers = []
    }

    /// Whether any enabled trigger shows an app's items, so the app list is worth refreshing as apps come and go.
    public var showsAppItems: Bool {
        triggers.contains { $0.isEnabled && $0.actions.contains(where: Self.showsApp) }
    }

    /// An app's menu bar items changed.
    public func itemsDidChange() {
        engine?.itemsDidChange(generation: engine?.pause?.generation)
    }

    /// Rebrab had no active profile to report, or didn't answer, so the triggers already acting go ahead
    /// without one. A switch left from before a restart is kept until a profile is named.
    public func stopWaitingForProfile() {
        engine?.stopWaitingForProfile()
    }

    /// Whether a trigger has switched profile and not yet switched back.
    public var isHoldingProfileSwitch: Bool {
        engine?.profile != nil
    }

    /// Asks macOS for a permission the editor needs right now, such as to fill in the place the Mac is at.
    public func requestPermission(_ permission: TriggerPermission) {
        guard permissionState(permission) == .notDetermined else { return }
        sources?.requestPermission(permission)
    }

    public func currentPlace() async -> (latitude: Double, longitude: Double)? {
        await sources?.currentPlace()
    }

    func stopSampling() {
        sources?.report = nil
        clockLook.forget()
        if needs != SourceNeeds() {
            needs = SourceNeeds()
            sources?.configure(needs)
        }
        activeAppTriggers = []
    }

    func startSampling() {
        let generation = engine?.pause?.generation
        sources?.report = { [weak self] change in self?.apply(change, generation: generation) }
        if generation != nil { apply({ _ in }, generation: generation) }
        sources?.refreshPermissions()
        reconfigureSources()
    }

    func apply(_ change: (inout TriggerEnvironment) -> Void, generation: UUID?) {
        guard let engine else { return }
        var environment = engine.currentReading
        environment.now = now()
        change(&environment)
        if let generation {
            guard engine.pause?.generation == generation else { return }
            engine.update(environment, generation: generation, pauseDuringFocus: false)
        } else {
            engine.update(environment)
        }
        // A reading changes no trigger, so only the clock can change what they need.
        if !clockLook.stillHolds(in: engine.environment) { reconfigureSources() }
    }

    func engineChanged() {
        guard let engine else { return }
        isPausedForZen = engine.pause?.zen == true
        waitingForHost = engine.pause?.synchronized == false
        channel?.synchronize(engine)
        environment = engine.currentReading
        refreshControls()
        statuses = Dictionary(uniqueKeysWithValues: triggers.map { trigger in
            (trigger.id, areTriggersOn || !trigger.isEnabled ? engine.status(of: trigger) : .allOff)
        })
        events = engine.log.events
        profileOverrideOwner = engine.canAct ? engine.profileOverrideOwner : nil
        guard engine.canAct else { return }
        // An app's items are asked for when a trigger that shows them starts, so the list isn't stale.
        let showingApps = Set(triggers.filter { engine.isActive($0.id) && $0.actions.contains(where: Self.showsApp) }.map(\.id))
        let started = showingApps.subtracting(activeAppTriggers)
        activeAppTriggers = showingApps
        if !started.isEmpty {
            wantsItems?()
        }
    }

    private static func showsApp(_ action: TriggerAction) -> Bool {
        if case .showApp = action { return true }
        return false
    }

    func reconfigureSources() {
        guard let engine, let sources, engine.pause?.canSample != false else { return }
        let enabled = runningTriggers.filter(\.isEnabled)
        let wanted = SourceNeeds(
            kinds: localSources(enabled.reduce(into: previewKinds) { $0.formUnion($1.condition.sources) }),
            scripts: enabled.flatMap { $0.condition.scripts },
            nextClockChange: clockLook.search(enabled, in: engine.environment)
        )
        guard wanted != needs else { return }
        needs = wanted
        sources.configure(wanted)
    }

    /// What the engine is given: nothing while every trigger is switched off.
    private var runningTriggers: [Trigger] {
        areTriggersOn ? triggers : []
    }
}

extension TriggersManager {
    // MARK: The switch above every trigger

    /// Switches every trigger on or off together. Off, whatever they show is let go, a profile they switched is
    /// switched back (or the chosen off profile is applied instead) and nothing watches the Mac.
    public func setTriggersOn(_ isOn: Bool) {
        guard isOn != areTriggersOn else { return }
        areTriggersOn = isOn
        store.set(isOn, forKey: Self.switchKey)
        if isOn {
            engine?.setTriggers(triggers)
            engine?.record(.allOn)
            requestPermissions(for: triggers)
        } else {
            engine?.suspend(applying: offProfile?.id)
        }
        reconfigureSources()
        engineChanged()
    }

    /// The profile to switch to when all triggers are switched off, or nil to switch none.
    public func setOffProfile(_ choice: ProfileChoice?) {
        offProfile = choice
        // Chosen while everything is already off, it applies at once rather than at the next switch off.
        if !areTriggersOn, let choice {
            engine?.applyOffProfile(choice.id)
            engineChanged()
        }
        if let choice, let data = try? JSONEncoder().encode(choice) {
            store.set(data, forKey: Self.offProfileKey)
        } else {
            store.removeObject(forKey: Self.offProfileKey)
        }
    }

    // MARK: Editing

    public func permissionState(_ permission: TriggerPermission) -> PermissionState {
        engine?.environment.permission(permission) ?? environment.permission(permission)
    }

    @discardableResult
    public func save(_ trigger: Trigger) -> Bool {
        guard trigger.isValid else {
            errorMessage = String(localized: "Fill in the condition and choose what the trigger does.")
            return false
        }
        var updated = triggers
        if let index = updated.firstIndex(where: { $0.id == trigger.id }) {
            updated[index] = trigger
        } else {
            updated.append(trigger)
        }
        guard Set(updated.filter(\.isEnabled).flatMap { $0.condition.watchedImages }).count <= TriggerControlState.maximumItems else {
            errorMessage = String(localized: "Watch up to \(TriggerControlState.maximumItems) icons at once. Turn off another icon trigger first.")
            return false
        }
        guard persist(updated) else { return false }
        // With every trigger switched off nothing watches, so a prompt now would come with no reason. It comes when
        // they are switched on.
        if areTriggersOn {
            requestPermissions(for: [trigger])
        }
        return true
    }

    public func setEnabled(_ enabled: Bool, id: UUID) {
        guard var trigger = triggers.first(where: { $0.id == id }) else { return }
        trigger.isEnabled = enabled
        save(trigger)
    }

    public func remove(id: UUID) {
        _ = persist(triggers.filter { $0.id != id })
    }

    /// Moves triggers in the list, which is their priority: the first one that applies a profile wins.
    public func move(fromOffsets: IndexSet, toOffset: Int) {
        var updated = triggers
        let moving = fromOffsets.sorted().map { updated[$0] }
        let destination = toOffset - fromOffsets.filter { $0 < toOffset }.count
        for index in fromOffsets.sorted(by: >) {
            updated.remove(at: index)
        }
        updated.insert(contentsOf: moving, at: min(max(destination, 0), updated.count))
        _ = persist(updated)
    }

    public func reset() {
        triggerStore.reset()
        triggers = []
        canEdit = true
        errorMessage = nil
        engine?.setTriggers([])
        reconfigureSources()
        engineChanged()
    }

    /// Asks for each permission the enabled triggers need that hasn't been decided, once each.
    private func requestPermissions(for triggers: [Trigger]) {
        guard let sources else { return }
        let needed = triggers.filter(\.isEnabled).reduce(into: Set<TriggerPermission>()) { $0.formUnion($1.requiredPermissions) }
        for permission in needed.sorted(by: { $0.rawValue < $1.rawValue }) where permissionState(permission) == .notDetermined {
            sources.requestPermission(permission)
        }
    }

    func persist(_ updated: [Trigger]) -> Bool {
        guard canEdit else { return false }
        do {
            try triggerStore.save(updated)
            triggers = updated
            errorMessage = nil
            engine?.setTriggers(areTriggersOn ? updated : [])
            reconfigureSources()
            engineChanged()
            return true
        } catch {
            errorMessage = String(localized: "The trigger could not be saved. Try again.")
            return false
        }
    }
}

extension TriggersManager {
    /// The profile in use changed, whoever changed it.
    public func profileDidChange(to id: UUID?, attempted: UUID? = nil) {
        engine?.profileDidChange(to: id, attempted: attempted, session: engine?.pause?.session)
    }

    /// Rebrab committed an apply tagged with a trigger's request ID (TriggerEngine.profileCommitted).
    public func profileCommitted(requestID: String, activeProfileID: UUID?, attempted: UUID?) {
        engine?.profileCommitted(requestID: requestID, activeProfileID: activeProfileID, attempted: attempted, session: engine?.pause?.session)
    }

    @discardableResult
    public func profileApplyFinished(_ reply: ThawProfileReplies.Applied) -> Bool {
        engine?.profileApplyFinished(reply, session: engine?.pause?.session) == true
    }

    /// Switches back from the profile a trigger switched to, now (PRF-014, TriggerEngine.endProfileOverride).
    public func endProfileOverride(of trigger: UUID) {
        guard engine?.endProfileOverride(of: trigger) == true else { return }
        engineChanged()
    }
}
