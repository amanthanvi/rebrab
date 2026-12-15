---
status: accepted
date: 2026-12-02
builds-on: 0003
---

# Accept a same-user-writable approval list; gate the menu bar deputy in memory

Rebrab keeps its list of apps approved for `rebrab://` links in its preferences, which any program running as the user
can write (#159). Such a program can list itself, pinned to its own code, with no dialog. Almost everything that gives
it is something it could already do by writing Rebrab's preferences or layout files directly. One thing it couldn't:
use Rebrab's Accessibility permission to press other apps' menu bar items (`activate-item`, `proxy-press`) and to
read their names and text (`list-items`, `dump-items`). That is a narrow crossing of the TCC boundary. We accept the
writable list and close the crossing instead. The list no longer decides those four routes:

- **`activate-item` and `list-items`** need **Menu Bar Access**: a yes in a dialog that names what it allows ("press
  items in your menu bar", "read your menu bar items"). The yes is held only in Rebrab's memory, keyed by the
  sender's identifier and pin (team, or code hash) and by the access. It is never written anywhere, so it ends when
  Rebrab quits. It is also cleared when the reveal lock relocks (the Mac locks, sleeps or its displays sleep, the user
  switches, or a reveal lock is turned on) and when Rebrab applies an Add or Remove from Privacy or resets all settings. Privacy waits for the app’s
  acknowledgement of the edit and revocation. A yes to
  read doesn't let the program press, nor the other way round.
- **`proxy-press` and `dump-items`,** the two diagnostics, ask every time and keep nothing.
- **List Menu Bar Items, the App Intents action (SET-021),** needs Menu Bar Access too. An intent can't learn its caller,
  so its yes is held for the intents as a whole, keyed by access only and apart from every sender's: no sender's yes
  admits an intent, and the intents' yes admits no sender.
  - **Its readers are any shortcut that runs,** including one any program running as the user starts with
    `shortcuts run`.
  - **It lasts one launch:** until Rebrab quits, the Mac locks or sleeps, or the same clear runs for an explicit
    Privacy action: turning "Let apps change settings" off, End Menu Bar Access Now, an approval edit, or Reset All
    Settings (#414, #415). Turning the switch on ends nothing, and a fresh yes given while it is off is kept.
    A run that finds the Mac locked or another user at it ends the yes too, so it isn't used again if the session
    comes back before that clear arrives.
  - **It is asked at the Mac only.** A locked screen or a session away from the console gets no dialog. The dialog
    closes itself after 60 s as unanswered, and as unanswered if the grants clear or the session locks or leaves the
    console while it is up, even if the session is back by the time it closes. A yes given across
    a clear is neither kept nor acted on, here and for `activate-item` and `list-items`.
  - List Menu Bar Profiles asks nothing: profile names are in a file any program running as the user can read.
- **Rebrab's own modules,** signed by its team, keep their access with no dialog. Triggers uses `list-items`.
- **A sender that uses an identifier of Rebrab's or a module's,** and isn't built in, is turned away before the list
  decides, for every route.
- **Privacy shows each approval's pin** and marks a row whose installed app isn't the program it's pinned to.
  Otherwise a forged entry under a real app's identifier would show that app's name and icon.

The code is `SettingsURIDeputy.swift`, `IntentDeputy.swift`, `admit` in `SettingsURIHandler+ApprovalDialog.swift`,
`RevealGate.relockAndHide` and `PrivacySettings`. `docs/URI_SCHEMES.md` and `docs/PERMISSIONS.md` say the same to
users.

## What the press and the read are

- **A press opens the item's menu, or does what a click on it does.** For some items that toggles something
  (`MenuBarItemManager+ExternalActivation.swift`, `MenuBarItemManager+Clicking.swift`), and the click fallback moves
  the pointer.
- **No route chooses a menu command, reads an open menu or types.**
- **The read is content, not only identity.** `list-items` and List Menu Bar Items (SET-021) return the same fields: an
  item's ID, its name, its section and, when known, its app's bundle identifier. A name can show what the item displays.
  Only `dump-items` reads more: each item's title, description, help and value.

## What's left, accepted

- **Writable routes.** The settings, reveal, layout and profile routes, and the reveal lock's switch, stay writable
  by any program running as the user.
  - A forged entry reaches them, and the program can turn the lock off, since the lock is a preference too.
  - `move-item` is left on the list: writing the layout record and relaunching Rebrab reaches the same moves.
- **Relays.** An app with live Menu Bar Access can relay requests for other programs until the access ends.
- **Readable dumps.** A dump from `dump-items` or **Settings → Troubleshooting → Diagnostics**
  is saved in `~/Library/Logs/Rebrab`, where every program the user runs can read it.
- **Module children.** Whether code planted in a bundled module's scripts runs with Rebrab's TCC grants is open
  (#351).
- **Other paths a program running as the user can still drive:**
  - **A saved shortcut** that uses "Open Menu Bar Item" can be run from the command line (inferred, not run). With
    List Menu Bar Items before it, it can press an item chosen when the shortcut runs, not one the person chose. The
    List step needs Menu Bar Access in that launch.
  - **Hotkey bindings are preferences,** so a program can point a chord the person uses at another item.
  - **The Character Viewer relay** answers a public notification by posting ⌃⌘Space within a second of real input
    (`CharacterViewerRelay.swift`). That's one fixed chord, not an item press.
  - **Debug builds' testing arguments** (`-RebrabPressOwnerlessOnStart`) press an item at launch. Release builds
    ignore them.
- **Corrected facts.**
  - `rebrabctl` reaches only `dump-items` of the four.
  - Its `restore-per-app-hides` forward is refused, because the `rebrabctl` tool is ad-hoc signed with no team
    (`RestoreFlag.isTrusted`).
  - Whether a program without Screen Recording can read status items' titles through the window server list wasn't
    verified. This decision doesn't rely on it.

## Considered options

- **C: a MAC over the list and the lock switch, keyed by a secret in the login keychain.** Rejected:
  - Rebrab's own read of the key must never raise a keychain prompt, and that isn't established.
  - The item can probably be deleted silently, and C's rule treated deletion like replacement.
  - The migration to it can be replayed, and a raw read or a read-modify-write would launder a forged entry into a
    signed list.
  - The signed and ad-hoc `.dev` builds would share one item.
  - The counter had no defined order.
  - **An older signed build that predates C ignores it.** Accessibility's record is keyed by identifier and team, so
    that build still holds the permission and honours the raw list. So C works only if it lands before the first
    Developer ID Release is distributed: now or never.
  - The council's two reviewers (Opus F4–F8, DeepSeek F10–F13) found these.
- **B: the list itself in the keychain.** Rejected, for the same deletion and replacement questions.
- **Allow `activate-item`, `list-items` and `move-item` only from Developer ID, Mac App Store or Apple signers.**
  Rejected. Once Menu Bar Access is held in memory, a forged entry reaches neither route whoever signed it. The rule
  would then only cost ad-hoc and Homebrew senders, and it doesn't stop relays.
- **Menu Bar Access for `move-item`.** Rejected, for the layout reason above.

## Consequences

- **A launcher sees one dialog per access per Rebrab launch,** and asks again after the Mac locks or sleeps.
- **A tool that dumps items is asked every time.**
- **Zen Mode stands the deputy down (MB-REV-016b).** No Menu Bar Access dialog comes up while Zen Mode is on: a sender
  that would be asked is refused first, and a held yes or a built-in sender presses only an item on show. This follows
  from Zen Mode's rule that nothing reveals unless the person asks at the Mac; it isn't a new decision about the gate.
- **The switch and End are explicit revocations (#414, #415).** Only the running app writes "Let apps change settings":
  Privacy shows the app's value and asks it to change. Off, End Menu Bar Access Now, an approval edit and Reset end both
  kinds of grant on the store admission checks before any preference write, and confirm only after reading back what
  admission reads. Off and End keep the gate's refusals and cooldowns; an approval edit and Reset still reset them. A
  dialog that is up across one of these is withdrawn, and its answer counts as unanswered. Off and Reset withdraw every
  ordinary settings dialog, Remove only one that would approve the removed app again, and End none.
- **In builds without a team signature,** the unsigned "Rebrab Test" build and `devrun.sh --ad-hoc`, Rebrab's
  modules aren't built in. Their requests are refused even when listed, as their dialog already was.
- **Thaw's partner app Floe (`com.thaw.floe`) stays in `builtInTrustedBundleIDs`,** but it is never signed by Rebrab's
  team. So it is refused even when listed, as its dialog already was.
