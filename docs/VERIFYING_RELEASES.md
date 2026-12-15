# Verify a Rebrab download

Get **Rebrab-1.1.0.dmg** and **SHA256SUMS** from the
[1.1.0 release](https://github.com/amanthanvi/rebrab-macos/releases/tag/v1.1.0).
The app requires Apple silicon and macOS 27.2 or later. Leave Gatekeeper enabled.

## Check the file

In Terminal, change to the folder containing both downloads. If Safari added a suffix to
either filename, use the correct files from the same release together in an empty folder.

```sh
cd ~/Downloads
shasum -a 256 Rebrab-1.1.0.dmg
grep '  Rebrab-1.1.0.dmg$' SHA256SUMS
```

The two lines should be identical. A checksum detects a damaged or mixed-up file.
The signing check below also verifies the publisher. If you downloaded both the disk
and the [corresponding source](SOURCE_DISTRIBUTION.md), check them together with
`shasum -a 256 -c SHA256SUMS`.

## Check the publisher

The following commands check the signature and ask macOS to assess the disk image.
The expected Developer ID team is **3SW53F7NYJ**.

```sh
codesign --verify --strict --verbose=2 \
  -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "3SW53F7NYJ"' \
  Rebrab-1.1.0.dmg
spctl --assess --type open --context context:primary-signature -v Rebrab-1.1.0.dmg
```

Expect a valid signature and an **accepted** assessment from **Notarized Developer ID**.
After copying the app into Applications, check the installed copy before opening it.

```sh
codesign --verify --deep --strict --verbose=2 \
  -R='identifier "com.amanthanvi.rebrab" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "3SW53F7NYJ"' \
  /Applications/Rebrab.app
spctl --assess --type execute -v /Applications/Rebrab.app
```

If a check fails, leave the file closed. Download it again from the release page.
If the failure persists, [report it privately](../SECURITY.md). Do not remove
quarantine attributes or override macOS security settings.

## Match the source

**Settings → About** shows the version, build and abbreviated commit. For 1.1.0,
expect build **3**. Match the commit prefix against the release tag and the full
commit in the source archive’s `SOURCE-MANIFEST.json`. The commands below read
the installed app’s metadata without launching it.

```sh
plutil -extract GitCommitSHA raw /Applications/Rebrab.app/Contents/Info.plist
plutil -extract LSMinimumSystemVersion raw /Applications/Rebrab.app/Contents/Info.plist
```

The [release guide](RELEASING.md) covers the full checks for contributors with Xcode.
Developer ID timestamps and Apple’s tickets vary between signed builds.
