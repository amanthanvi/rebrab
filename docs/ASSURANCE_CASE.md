# Rebrab security model

Rebrab is a local utility for a person signed in to their own Mac. It can change system-wide
menu bar preferences and act on other apps through Accessibility. The app uses the hardened
runtime and runs outside the App Sandbox. The controls extension is sandboxed. No account or
Rebrab-operated server is required.

[Report a problem privately](../SECURITY.md) · [Permissions](PERMISSIONS.md) · [Network access](NETWORK.md)

## What crosses each boundary

| Boundary | Protection and limitations |
| --- | --- |
| Person to app | Setup requires Accessibility. Screen Recording, selected files, module controls and network switches are separate. See [Permissions](PERMISSIONS.md). |
| App to macOS | Rebrab serializes menu bar writes, journals originals and checks results. Per-app changes can persist after quit. Individual Apple switches require a separate choice. **Restore Original Layout and Quit…** needs the journal and file access. Temporarily disabling auto-hide can help if the bar is unreadable. |
| Other apps to Rebrab | [URL routes](URI_SCHEMES.md) check the requested operation and caller. Item reads and presses have additional approvals. [AppleScript](APPLESCRIPT.md) requires a fresh decision for commands carrying data, acting on items or accessing profiles. [Shortcuts](PERMISSIONS.md#menu-bar-access-for-shortcuts) has its own session approval. |
| Rebrab to bundled apps | Scripts, Triggers and Widgets use an authenticated local socket. The app checks module location, signing identity and process details. See [launch and reopen limits](PERMISSIONS.md#module-launch-and-communication). Notch modules run inside Rebrab. |
| Rebrab to the network | [Automatic update checks, widget requests, notch Weather and album searches](NETWORK.md) start off. Manual update checks and downloads contact GitHub on request. Other apps, scripts, macOS and file providers have their own network access. |
| Rebrab to disk | [Profiles, backups, agent configuration copies and diagnostic files](FILE_LOCATIONS.md) can reveal private information. Folder sync is optional and writes readable files. Clipboard History has separate encrypted storage. |
| Project to installer | Rebrab verifies a requested download and leaves the app replacement to you. For a browser download, [check the image and signature](VERIFYING_RELEASES.md). |

## Where trust ends

**Your login session.** A program running as you can change preferences, profiles and
ordinary URL approvals. It could approve itself, turn off reveal lock or enable network
switches. Rebrab holds Menu Bar Access for reads and presses in memory. A permitted app
can relay actions. Other software can invoke a shortcut. See the
[approval design](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md)
and [revocation controls](PERMISSIONS.md#who-may-change-settings-through-a-link).

**Programs you select.** Automatic script choices expire on module restart. The module checks
the selected regular file's identity and SHA-256 content before each use. Changes require a new
selection. This does not authenticate a program's dependencies, prevent concurrent replacement
between checking and launching, or restrict what the program can do. Treat it as code running
under your account with potentially sensitive permissions. A separate process does not guarantee
that macOS attributes its privacy permissions separately. A program run from a menu action is
also trusted code. See [Automatic scripts](PERMISSIONS.md#automatic-scripts).

**Agent hooks.** Codex and Claude Code may pass sensitive input to the bundled helper.
It forwards a limited status message with hashed identifiers over a same-user socket.
This check authenticates the user only. Other programs running as you can forge status.
Check the agent itself before making decisions. Installation saves a private copy of
the original configuration, which can contain secrets. [Remove hooks](RESET_AND_UNINSTALL.md#remove-agent-hooks)
before moving or deleting Rebrab.

**Clipboard History.** The [recording choice](PERMISSIONS.md#clipboard-history) is
separate from the module switch and macOS Paste from Other Apps. The app checks the
unlocked console session. It uses AES-GCM for payloads, indexes and preferences, with
separate history and settings keys in the local login keychain. The number of rows,
random revisions and ciphertext lengths can be observed. These protections do not
isolate history from a compromised app or unlocked session. Exclusions are best
effort. Another app can read or replace contents on the general clipboard. A paste
checks the target process and clipboard change count, but macOS offers no atomic
check-and-replace operation.

**Folder sync.** Anyone with access to the [chosen folder](FILE_LOCATIONS.md#sync-between-macs)
can read the shared history. A writer can propose changes. Revision checks detect
conflicts and stale decisions, but cannot authenticate who wrote a file. Incoming
edits require review. Applying them backs up local sync data and can update matching
saved profiles. Existing local bindings can use those profiles later. Disconnecting
leaves previously shared revisions in place.

**Screen visibility.** macOS can briefly show hidden items during system transitions. One app’s
items can reappear together. Quitting, restoring a backup or changing profiles can reveal items.
[Zen Mode pauses Triggers](URI_SCHEMES.md#how-zen-mode-pauses-triggers). A switch that has
already started can finish. Manual actions, Focus changes and approved external requests
can still switch profiles and run scripts. For confidential work, close sensitive apps or
share just the intended window. See [screen sharing limits](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing).

**Local diagnostics.** The logger marks message bodies private in the unified log. macOS logging
configuration can affect what is retained. Detailed file logging still includes message text,
and an exported archive can include pictures. Review copies before sharing. Avoid including raw
diagnostics in a public issue.

**Updates.** Release information and the disk image digest both come from GitHub.
The updater also checks Developer ID and notarization for the disk image and app,
the expected signing team (`3SW53F7NYJ`), identifiers, version, minimum macOS version
and Gatekeeper assessments. It mounts the image read-only, checks the SHA-256 digest
before and after verification and preserves quarantine. Only the exact original
1.0.0 and 1.1.0 disk images may carry the old repository name. Release notes appear
as plain text. A valid signature cannot establish that a release is free of defects.

**OS compatibility.** The menu bar mechanism relies on private system behavior, which can change
between macOS updates. A successful signature check does not certify compatibility. Keep a layout
backup, keep the shared recovery journal, and follow [uninstall](RESET_AND_UNINSTALL.md#uninstall)
before removing the last copy of Rebrab.

## Verification for contributors

- The [menu bar boundary](MENUBAR_CONTROL_BOUNDARY.md) maps the control paths, the tests and
  the remaining live checks. Run hosted tests and the package suites as described in [Development](DEVELOPMENT.md).
- The network inventory and public log privacy tests check the source for changes in logging
  and network access. They check known patterns and include explicit allowances.
- Tests use disposable state for script selection, caller identity, recovery, encrypted
  clipboard data, hook edits, sync conflicts and update failures. Real permission
  attribution, cross-device sync, agent behavior and hardware controls need separate
  live checks.
- Release builds use the [packaging checks](RELEASING.md) and the [user-facing verification steps](VERIFYING_RELEASES.md).
  Additional entitlements, runtime exceptions, network destinations and permission requests need
  review when a feature adds them.
