# Security policy

## Report a security or privacy problem

[Report a vulnerability privately on GitHub](https://github.com/amanthanvi/rebrab/security/advisories/new).
Keep the details out of public issues, pull requests and discussions. If the private form is
unavailable, open an issue asking for a private channel without describing the problem.

Include the Rebrab version and build, macOS version, the permissions and settings involved,
what you expected and what you observed. Use a disposable profile and made-up item names if
you can. Leave out credentials, raw agent events or configuration backups, clipboard contents,
sync files, full diagnostics, profile exports and desktop screenshots. If a short excerpt
is essential, check it for personal information first.

Report ordinary bugs with the [bug form](https://github.com/amanthanvi/rebrab/issues/new/choose).
For a missing menu bar item, see [recovery and removal](docs/RESET_AND_UNINSTALL.md).

## Supported software

This policy covers the current stable release for Apple silicon on macOS 27.2 or later.
Please also report issues on the default branch. Development features and older releases
have no separate maintenance branch. For a bug confined to an upstream project, contact
that project's maintainers through their security policy.

Use **Check for Updates…** in About’s **More** menu or visit
[Rebrab Releases](https://github.com/amanthanvi/rebrab/releases/latest). Automatic
checks are optional and default to off. **Download and Verify…** checks the image
and app before saving. Installation is manual. For a browser download,
[verify the disk image](docs/VERIFYING_RELEASES.md) first. Leave Gatekeeper and
quarantine protections in place.

## Before granting access

- Rebrab uses Accessibility to control other apps’ menu bar items. Screen Recording
  can capture item pictures, including for enabled icon triggers. [Permissions](docs/PERMISSIONS.md)
  explains narrower file grants for ordering and Per-app hiding. Full Disk Access is
  unnecessary for ordinary setup.
- Rebrab runs outside the App Sandbox. Only run trusted programs. They can inherit
  the launching module’s permissions and use the network independently of Rebrab’s
  [network switches](docs/NETWORK.md).
- Review app approvals and end temporary Menu Bar Access in **Settings → Privacy**.
  [AppleScript](docs/APPLESCRIPT.md) and [Shortcuts](docs/PERMISSIONS.md#menu-bar-access-for-shortcuts)
  have different approval lifetimes. Reveal lock cannot guarantee secrecy on a
  shared screen or protect settings from other software running as you.
- [Clipboard filters](docs/PERMISSIONS.md#clipboard-history) may miss secrets.
  [Shared revisions](docs/FILE_LOCATIONS.md#sync-between-macs) are readable by
  anyone with folder access. [Agent hook backups](docs/FILE_LOCATIONS.md#clipboard-and-agents)
  can include secrets from your configuration.
- Before uninstalling, [remove hooks and restore the menu bar](docs/RESET_AND_UNINSTALL.md#uninstall).
  See [the security model](docs/ASSURANCE_CASE.md) for more on what these checks cover.
