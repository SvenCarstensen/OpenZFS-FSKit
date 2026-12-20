# OpenZFS FSKit installer

For Apple silicon on macOS 27 or later. This is experimental software.
Keep independent backups and use disposable data for testing. The application
uses FSKit and a user-space service. Installation does not change startup
security, install a kernel extension, partition disks or import a pool.

## On the receiving Mac

1. Open **OpenZFS Installer**. It uses the first supported language in
   macOS preferences (German, English, French or Spanish) and defaults to
   English. The first page also offers a language picker.
2. Select the app, optional command-line tools and optional zsh PATH update.
   The installer checks the signatures, profiles, destination, running apps
   and mounts before copying into `~/Applications/ZFSFSKit.app`. For an
   upgrade, first eject the volume, wait for export and quit the running app.
3. Launch the installed copy. Use **File System Extension Settings…** to
   enable **OpenZFS Filesystem Extension**. Keep just one installed copy.
4. To transfer an existing direct-device pool, read the matching guide
   before connecting the SSDs. Keep the private registration file separate
   from the distributable installer. Never initialize individual members.
   The verified mount is registered under **Locations** in Finder. macOS
   can classify a URL-based FSKit volume as nonlocal. The host checks the
   mount identity before requesting a Finder entry and leaves global Finder
   preferences alone. Finder's volume-list API is deprecated. If unavailable,
   press Command-Shift-G in Finder and enter the returned mount path.
5. After ejecting, wait for the service to export the pool successfully
   before disconnecting any drive.

[Deutsch](Hinweise.txt) · [English](Readme.txt) · [Français](Lisez-moi.txt) · [Español](Leeme.txt)

For a read-only check of the installer itself, run
`"OpenZFS Installer.app/Contents/MacOS/OpenZFSInstaller" --check`.
Add `--language de`, `en`, `fr` or `es` to check a specific translation.

## Terminal commands

The optional links live in `~/.local/bin`. Existing commands take priority.
The installer skips both short names if either conflicts with an existing
command. The explicit `zfs-fskit` forms work without the shortcuts.

```sh
~/.local/bin/zfs-fskit --help
~/.local/bin/zfs-fskit register-config "$HOME/Downloads/pool.json"
~/.local/bin/zfs-fskit mount-instructions TerraMas
~/.local/bin/zfs-fskit zpool status TerraMas
~/.local/bin/zfs-fskit zpool list
~/.local/bin/zfs-fskit zfs list
```

Registration checks the partition UUIDs, sizes and pool GUID against the
attached drives. Direct device access requires local administrator approval.
The compatibility commands cover these queries, offline `zpool scrub POOL`
and offline `zfs snapshot POOL@NAME`. Mounted status reports the mount
only. Offline operations check the stored GUID before invoking the device
opener. Keep all drives connected throughout the operation. The opener
does not repeat the stored GUID check inside the same mutating invocation.

The bundle also includes `zfs-fskit-host`, `zfs-fskit-files`,
`zfs-fskit-pool` and `zfs-fskit-disks`. See the
[direct-device guide](../../../../../tests/fskit/DISKS.md) for restrictions.

## Build and verification

Follow the [signing guide](../packaging/README.md) to set the seven local
`FSKIT_*` signing variables, including the three profiles. Run from the
repository root in a fresh source tree with the required Homebrew libraries.

```sh
export MACOSX_DEPLOYMENT_TARGET=27.0
./scripts/fskit-build.sh
make check-fskit
make check-fskit-installer
make fskit-lab FSKIT_APP_GROUP="$FSKIT_SIGNING_GROUP"
python3 -B scripts/fskit-installer.py --channel development --xcode-archive \
    --build-dir . --output-dir .local-build/installer
```

A development DMG is restricted to devices included in all three profiles.
The extra `Xcode` directory holds a private archive and automatic export
settings. Never distribute the archive, signing logs or development profiles.
An authorized account in Xcode can export a Developer ID build. The following
command allows Xcode to manage signing assets with Apple.

```sh
d=.local-build/installer/Xcode
xcrun xcodebuild -exportArchive -allowProvisioningUpdates \
    -archivePath "$d/OpenZFS Installer.xcarchive" \
    -exportOptionsPlist "$d/ExportOptions.plist" -exportPath "$d/Export"
```

Verify the host, extension, service, binaries, profiles and entitlements after
export. For [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
with Xcode, use a copy of the export options with method `developer-id` and
destination `upload`. Only perform this step with permission to submit to
Apple. After acceptance, copy the exact submitted installer out of the
archive's `Submissions` directory. Run the following in the staging directory.

```sh
installer="OpenZFS Installer.app"
host="$installer/Contents/Helpers/ZFSFSKit.app"
for app in "$host" "$installer"; do
    xcrun stapler staple "$app" && xcrun stapler validate "$app" || exit 1
    codesign --verify --deep --strict --all-architectures "$app" || exit 1
    syspolicy_check distribution "$app" || exit 1
done
```

Distribute the stapled installer app in a ZIP together with the four text
guides, license notices and instructions for obtaining the matching source.
Repeat the ticket, integrity and distribution checks after extracting the ZIP.

With locally available Developer ID signing credentials, set the seven
variables to the corresponding Developer ID identity, team and profiles.
The following command signs the DMG and explicitly submits it to Apple
using an existing notarytool keychain profile. It publishes only after Apple
accepts the submission and the stapled ticket validates.

```sh
python3 -B scripts/fskit-installer.py --channel developer-id \
    --notary-profile "$NOTARY_PROFILE" --build-dir . \
    --output-dir .local-build/release
```

Omit `--notary-profile` for a local unstapled build. Each output directory
should be new. No credentials or media-specific data belong in the repository.
