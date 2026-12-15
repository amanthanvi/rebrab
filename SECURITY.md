# Security policy

## Report a security or privacy problem

[Report a vulnerability privately on GitHub](https://github.com/amanthanvi/rebrab-macos/security/advisories/new).
Keep the details out of public issues, pull requests and discussions. If the private form is
unavailable, open an issue asking for a private channel without describing the problem.

Include the Rebrab version and build, macOS version, the permissions and settings involved,
what you expected and what you observed. Use a disposable profile and made-up item names if
you can. Leave out credentials, full diagnostic archives, profile exports and screen captures
of your desktop. If a short excerpt is essential, check it for personal information first.

Report ordinary bugs with the [bug form](https://github.com/amanthanvi/rebrab-macos/issues/new/choose).
For a missing menu bar item, see [recovery and removal](docs/RESET_AND_UNINSTALL.md).

## Supported software

The current stable release for Apple silicon on macOS 27.2 or later receives security fixes.
Please also report issues on the default branch. Development features and older releases
have no separate maintenance branch. For a bug confined to an upstream project, contact
that project's maintainers through their security policy.

Rebrab is distributed directly. Download updates from [Rebrab Releases](https://github.com/amanthanvi/rebrab-macos/releases).
Version 1.0 uses manual updates. [Verify the disk image](docs/VERIFYING_RELEASES.md) before
installing it. Do not bypass Gatekeeper or remove a quarantine attribute to open it.

## Before granting access

- Rebrab uses Accessibility to work with other apps’ menu bar items. Optional Screen Recording
  can capture item pictures. [Permissions](docs/PERMISSIONS.md) explains narrower file grants
  for ordering and Per-app hiding. Full Disk Access is unnecessary for ordinary setup.
- Rebrab works outside the App Sandbox. Run scripts and programs only from sources you trust.
  Their actions and network use are separate from the built-in [network switches](docs/NETWORK.md).
- Reveal lock helps keep items out of sight. It cannot guarantee secrecy during screen sharing
  or protect your settings against other software running as you.
- An app authorized to read or press other apps’ items can exercise that access until revoked.
  Use **Settings → Privacy** to review access. See [the security model](docs/ASSURANCE_CASE.md)
  for limits and [file locations](docs/FILE_LOCATIONS.md) for data that can be sensitive.
