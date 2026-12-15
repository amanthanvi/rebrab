//
//  HeldSectionReveals.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// The hidden section, kept open by modules with rebrab://reveal-section?section=hidden&hold=true.
/// It closes again when the last holder lets go, and a module that quits lets go of everything, so a
/// crash can't leave it open.
///
/// A hold never fights you. A section you had open yourself before the first hold stays open when the
/// last one ends, and one you close by hand stays closed until the next hold begins.
@MainActor
final class HeldSectionReveals {
    /// The app's held section, for the automatic rehide paths, which leave a held section alone.
    static var current: HeldSectionReveals?

    private let isRevealed: () -> Bool
    private let reveal: () -> Void
    private let conceal: () -> Void
    /// Whether nothing may be shown now: Zen Mode is on, which keeps hidden items out of sight (#245), or its end waits for
    /// a drag to stop (MB-REV-016b).
    private let isSuppressed: () -> Bool
    /// Whether the holds own the reveal on show (#416). Nil in a test without a bar: then a section open before the first
    /// hold isn't theirs, as before.
    private let ownsReveal: (() -> Bool)?
    /// Whether an independent section panel takes precedence now: the hold stays registered and shows nothing (#416).
    private let isParked: () -> Bool
    /// Gives the reveal on show away, if it is the holds' own: a Hidden shown again after Always Hidden that was the person's
    /// or Rebrab's comes back as theirs (#491). Nil in a test without a bar.
    private let disown: (() -> Void)?
    private var holders: Set<String> = []
    private var wasRevealedBeforeHold = false
    /// Whether the holds' own show waits behind a section panel: withheld while the panel took precedence, or displaced
    /// by it (#416). Only then does the panel's close bring the section back (`MenuBarManager.reconcileParkedHold`).
    private(set) var waitsBehindPanel = false
    /// Whether the held Hidden showed when Always Hidden last opened inline over it, or a hold began or came back
    /// (`revealAgainIfHeld`) since (#482). Opening Always Hidden shows Hidden with it, so this, not what is shown now,
    /// tells a Hidden the person closed by hand from one the hold only owed then, as at Zen's end or behind a panel.
    private var showedUnderAlwaysHidden = false
    /// Whether the Hidden Always Hidden last opened over was the holds' own, or not showing, so the hold only owed it (#491).
    /// A Hidden the person or Rebrab had open is shown again after Always Hidden's automatic close as the person's or
    /// Rebrab's, not the holds'.
    private var hiddenWasHoldsUnderAlwaysHidden = true
    /// A reshow after Always Hidden's automatic close that a panel or Zen held back, while the Hidden under it wasn't the
    /// holds': the hold's next return, at the panel's close or Zen's end, gives its reveal away too (#494). Spent by that
    /// return, made or refused by the reveal lock; cleared once the person's Hidden can no longer be the one coming back.
    private var givesNextReturnAway = false

    init(
        isRevealed: @escaping () -> Bool,
        reveal: @escaping () -> Void,
        conceal: @escaping () -> Void,
        isSuppressed: @escaping () -> Bool = { false },
        ownsReveal: (() -> Bool)? = nil,
        isParked: @escaping () -> Bool = { false },
        disown: (() -> Void)? = nil
    ) {
        self.isRevealed = isRevealed
        self.reveal = reveal
        self.conceal = conceal
        self.isSuppressed = isSuppressed
        self.ownsReveal = ownsReveal
        self.isParked = isParked
        self.disown = disown
    }

    /// Whether the reveal on show is the holds' own, which their last release closes.
    var ownsPresentation: Bool {
        ownsReveal?() ?? (!wasRevealedBeforeHold && isRevealed())
    }

    var isHeld: Bool {
        !holders.isEmpty
    }

    /// Whether the paths that close a section on their own may close this one. A hold keeps only the
    /// hidden section open, whoever opened it, and Visible's close with it, which closes Hidden too; the always-hidden
    /// section closes as it would. A hold that waits behind a panel that is still up keeps no rehide back: the panel closes
    /// as it would, and the hold comes back after it (#416). What the last release closes is a separate question (``ownsPresentation``).
    static func mayConceal(_ section: MenuBarSection.Name, holds: HeldSectionReveals? = .current) -> Bool {
        guard section == .hidden || section == .visible, let holds, holds.isHeld else { return true }
        return holds.waitsBehindPanel && holds.isParked()
    }

    func makeCurrent() {
        Self.current = self
    }

    /// The holds for manager's menu bar. A hold reads the bar itself, through the section controller: the
    /// Rebrab Bar panel, which a full bar would otherwise open, leaves the hidden apps hidden and closes at the
    /// next click, so a hold there would hold nothing, and an open panel doesn't count as revealed. The reveal
    /// is forced onto the bar inside ``RevealAttribution/moduleHold(_:)``: it is Thaw's own and leaves the app
    /// menus alone, so it never takes focus from the app in front.
    /// - Parameter showHidden: shows the hidden section, forcing it onto the bar when asked; tests replace it.
    static func make(
        for manager: MenuBarManager,
        showHidden: @escaping @MainActor (MenuBarManager, _ forcingInline: Bool) -> Void = { $0.section(withName: .hidden)?.show(forcingInline: $1) }
    ) -> HeldSectionReveals {
        HeldSectionReveals(
            isRevealed: { [weak manager] in manager?.sectionController.isSectionHidden(.hidden) == false },
            reveal: { [weak manager] in
                guard let manager else { return }
                manager.revealAttribution.moduleHold { showHidden(manager, true) }
            },
            // Closes the holds' own inline Hidden only: not Always Hidden, the Rebrab Bar or any grant (#416).
            conceal: { [weak manager] in manager?.withdrawHoldOwnedHidden() },
            isSuppressed: { [weak manager] in manager?.automaticRevealsHeldForZen == true },
            ownsReveal: { [weak manager] in manager?.holdOwnsHiddenReveal == true },
            isParked: { [weak manager] in manager?.independentPanelTakesPrecedence == true },
            // Only a reveal the holds own changes: the reshow after Always Hidden's close, or the return owed for one a panel or
            // Zen held back (#494), if it was made. A refused, parked or suppressed one made none, and nothing else on show
            // is a hold's.
            disown: { [weak manager] in
                guard let manager, manager.holdOwnsHiddenReveal else { return }
                manager.revealAttribution.takeOwnership(of: manager.revealAttribution.episode)
            }
        )
    }

    /// The app's own, made the first time a module asks for the section.
    static func live(appState: AppState) -> HeldSectionReveals {
        if let current {
            return current
        }
        let holds = make(for: appState.menuBarManager)
        holds.makeCurrent()
        return holds
    }

    /// Reveals a held section again through its hold, as when Zen ends: a plain reveal on a full bar would
    /// open the Rebrab Bar panel, which drops what the hold shows. Returns false when nothing holds section.
    static func revealAgainIfHeld(_ section: MenuBarSection.Name, holds: HeldSectionReveals? = .current) -> Bool {
        guard section == .hidden, let holds, holds.isHeld else { return false }
        // The hold's return: a Hidden it owed, as Zen's end or a panel's close does, counts as shown under Always Hidden (#482).
        holds.showedUnderAlwaysHidden = true
        // Held, but nothing is shown while Zen Mode is on, and it waits while a section panel takes precedence (#416).
        if holds.isRevealed() {
            // Shown already, as when an inline show closed the panel it waited behind: nothing parks it now. That reveal is
            // the person's or Rebrab's, so the return owed for a held-back reshow is spent (#494).
            holds.waitsBehindPanel = false
            holds.givesNextReturnAway = false
        } else if !holds.isSuppressed() {
            holds.showOrWait()
            // The return owed since Always Hidden's close, made or refused by the reveal lock, is the person's (#494).
            if !holds.waitsBehindPanel, holds.givesNextReturnAway {
                holds.givesNextReturnAway = false
                holds.disown?()
            }
        }
        return true
    }

    /// Shows the holds' section, or, while a section panel takes precedence, waits behind it.
    private func showOrWait() {
        waitsBehindPanel = isParked()
        if !waitsBehindPanel { reveal() }
    }

    /// A section panel displaced the holds' own inline section (#416): they wait behind it.
    func waitBehindPanel() {
        if isHeld { waitsBehindPanel = true }
    }

    /// The person closed the section, or the panel it waits behind, by hand: the holds stay closed until another hold
    /// begins (#416).
    func closedByHand() {
        waitsBehindPanel = false
        givesNextReturnAway = false
    }

    /// Runs what closes a section on its own, unless a module holds that section open.
    static func concealUnlessHeld(_ section: MenuBarSection.Name, _ conceal: () -> Void) {
        guard mayConceal(section) else { return }
        // Closing an inline Always Hidden closes the held Hidden shown with it: the hold shows it again, as an automatic
        // reveal the reveal lock may refuse (#482). Not a Hidden the person closed before Always Hidden opened.
        let showsHiddenAgain = section == .alwaysHidden && current?.showsAgainAfterAlwaysHidden == true
        conceal()
        if showsHiddenAgain { showAgainAfterAlwaysHidden() }
    }

    /// Shows the held Hidden again after an automatic close of an inline Always Hidden closed it (#482, #485). A Hidden
    /// that wasn't the holds' when Always Hidden opened over it comes back as its opener's, so the last release leaves it
    /// open, as it would have had Always Hidden not opened (#491). The hold's other returns (Zen's end, a panel's close)
    /// bring back the holds' own, unless a reshow they held back is owed (`givesNextReturnAway`, #494).
    static func showAgainAfterAlwaysHidden(holds: HeldSectionReveals? = .current) {
        guard let holds, revealAgainIfHeld(.hidden, holds: holds), !holds.hiddenWasHoldsUnderAlwaysHidden else { return }
        // Held back by a panel or Zen: the return they owe is given away instead (#494). Refused by the lock: none is owed.
        if holds.waitsBehindPanel || holds.isSuppressed() {
            holds.givesNextReturnAway = true
        } else {
            holds.disown?()
        }
    }

    /// Always Hidden opens inline: the held Hidden comes back after its automatic close only if it shows now, or the hold
    /// returns or begins again before the close (#482); and it comes back as the holds' only if it was the holds', or not
    /// showing (#491). Called before the show, while Hidden's own reveal is on show.
    func alwaysHiddenOpens() {
        showedUnderAlwaysHidden = isHeld && isRevealed()
        hiddenWasHoldsUnderAlwaysHidden = !isRevealed() || ownsPresentation
        givesNextReturnAway = false
    }

    /// Whether an automatic close of an inline Always Hidden, which closes the held Hidden with it, should show it again:
    /// the rehide (#482), and a lapsed grant or a relock (#485), read it before they close.
    var showsAgainAfterAlwaysHidden: Bool {
        isHeld && showedUnderAlwaysHidden && isRevealed()
    }

    /// Holders went from none to some, or back: a reveal's room depends on it (RevealRoomGates.hiddenHeld). Tests replace it.
    static var heldDidChange: @MainActor () -> Void = { MenuBarControlSession.shared.controller?.replanRoom() }

    func hold(for sender: String) {
        let wasHeld = isHeld
        if holders.isEmpty {
            wasRevealedBeforeHold = isRevealed()
        }
        // Every hold, a second sender's or a repeated one, keeps Hidden open, under an Always Hidden open now too (#482).
        showedUnderAlwaysHidden = true
        holders.insert(sender)
        if !wasHeld { Self.heldDidChange() }
        // While Zen Mode is on the hold is kept and the section stays hidden; Zen's end shows it (revealAgainIfHeld). A
        // section panel up now keeps it parked: registered, and showing nothing over the panel until it closes (#416).
        if !isRevealed(), !isSuppressed() {
            showOrWait()
        }
    }

    func release(for sender: String) {
        guard holders.remove(sender) != nil, holders.isEmpty else { return }
        waitsBehindPanel = false
        givesNextReturnAway = false
        if ownsPresentation {
            conceal()
        }
        // Room comes back only if the user's reveal is still in force and every gate passes (#132 round 1, item 4).
        Self.heldDidChange()
    }

    /// Lets go of what one sender held, as when it quits.
    func releaseAll(for sender: String) {
        release(for: sender)
    }

    /// Every sender that holds the section now, for Privacy's withdrawal (#416).
    var senders: Set<String> {
        holders
    }

    /// Privacy's logical withdrawal (#416): these senders hold nothing from now on, and nothing is concealed yet.
    /// Returns whether that left the section with no holder, which ``concealIfUnheld()`` acts on after the writes.
    func withdraw(senders withdrawn: Set<String>) -> Bool {
        let before = holders.count
        holders.subtract(withdrawn)
        if holders.isEmpty {
            waitsBehindPanel = false
            givesNextReturnAway = false
        }
        return before > 0 && holders.isEmpty
    }

    /// The physical step after a withdrawal left no holder: closes the section as the last release would, unless a
    /// hold was made since.
    func concealIfUnheld() {
        guard holders.isEmpty else { return }
        if ownsPresentation {
            conceal()
        }
        Self.heldDidChange()
    }
}
