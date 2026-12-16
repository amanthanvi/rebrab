# Versions and updates

Rebrab 1.2.0 requires **macOS 27.2 or later on Apple silicon**. Open **Apple menu → About This Mac**
to check your macOS version and chip.

## Find your version

Right-click Rebrab’s menu bar icon and choose **Settings… → About**. If you see a single settings
page, click **All Settings** first. About shows the version and build number. Include both when
[reporting an issue](../FREQUENT_ISSUES.md#before-you-file-a-bug).

## Check from Rebrab

1. Open **Settings → About → More → Check for Updates…**. **Stable** shows regular
   releases. **Include previews** also considers prereleases, which can be less reliable.
2. Read the notes. Choose **Download and Verify…** and a new filename. Rebrab checks
   the download against GitHub’s SHA-256 digest, checks the signed disk and app against
   the publisher’s Developer ID, and asks macOS to assess both.
3. Choose **Show in Finder** after verification. Quit Rebrab, open the disk image and
   drag **Rebrab** into **Applications**. Replace the old copy, eject the disk image and
   reopen Rebrab. Check the version and build in **About**.

**Check for updates automatically** is optional. With it on, Rebrab checks about once
a day on power. Turn on **Check every two days on battery** to reduce checks while
unplugged. You choose when to download and install. See [network access](NETWORK.md#software-updates).

**What’s New…** always shows the notes bundled with your installed copy.

## Update manually

1. Compare your version with [the latest release](https://github.com/amanthanvi/rebrab/releases/latest).
   Read the release notes for any changes to system requirements or settings.
2. If a newer version has a disk image (`.dmg`) under **Assets**, download it. GitHub’s
   **Source code** archives are for [building from source](DEVELOPMENT.md#build).
3. Quit Rebrab before replacing it. Open the disk image and drag **Rebrab** into **Applications**,
   replacing the old copy.
4. Eject the disk image, open Rebrab from Applications and check **Settings → About** again.

Your [settings and profiles](FILE_LOCATIONS.md) live outside the app. Keep those files in
place when updating. See the [changelog](../CHANGELOG.md) for version history.
