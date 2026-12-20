# OpenZFS FSKit installer

OpenZFS FSKit 2.4.1 (build 2419) runs on Apple silicon with macOS 27 or later.
The experimental installer uses FSKit and a user-space pool service. Keep independent
backups and use disposable data for testing.

## Install and connect

1. Open **OpenZFS Installer.app**. The app and menu bar icon install per user in
   `~/Applications/ZFSFSKit.app`. The command-line tools are selected by default.
   Adding them to zsh’s PATH is optional. Before an upgrade, eject any mounted pool,
   wait for export, and quit the installed app and its menu.
2. The menu starts automatically after installation for the current login session.
   After a later login, open the installed **OpenZFS FSKit** app to start the menu. In that app,
   choose **File System Extension Settings…** and enable **OpenZFS Filesystem Extension**.
3. Export an existing pool on its original Mac before moving the SSDs. Open the
   OpenZFS menu bar icon, choose **Register existing pool…**, select your private
   `pool.json`, and wait for registration to finish. Select the pool and choose **Mount…**.
   The volume appears in Finder under **Locations**. **Open in Finder** also
   refreshes the sidebar entry for the current mount. If necessary, enter the path
   shown in Terminal with Command-Shift-G.
4. Keep the Terminal window opened by the menu running through authorization and
   completion. For a menu-started mount, eject in Finder to end the session and
   export automatically. Disconnect the enclosure after Terminal confirms export.

Use the menu bar while connected. **Open OpenZFS…** brings the running app
forward. If the app has quit, the menu can display the mounted volumes
without asking Launch Services to register the app again. This avoids
interrupting the filesystem extension. Eject before updating the software.

The menu also provides status, scrub, root dataset snapshots, pool creation and
destruction, and replacement of one failed SSD. Eject and wait for export before
maintenance. A red dot signals that a check is needed. Use **Finalize replacement…**
to check a pending replacement after an interruption. Rebuilds require explicit action
and a replacement SSD with an empty GPT ZFS partition at least as large as the old one.
This build supports RAIDZ1 pools created by this project. Physical pools require four
supported SSDs in the supported TerraMaster enclosure.

[Deutsch](Hinweise.txt) · [English](Readme.txt) · [Français](Lisez-moi.txt) · [Español](Leeme.txt)

## Terminal

From the directory containing the installer, run as the receiving user. `--check`
performs read-only preflight checks. `--install` installs the default app and CLI links
without editing PATH, then opens the menu.

```sh
installer='./OpenZFS Installer.app/Contents/MacOS/OpenZFSInstaller'
"$installer" --check
"$installer" --install
```

Optional links live in `~/.local/bin`. Use explicit `zfs-fskit` forms when an existing
`zfs` or `zpool` command takes precedence. [Direct-device guide](../../../../../tests/fskit/DISKS.md)

```sh
~/.local/bin/zfs-fskit --help
~/.local/bin/zfs-fskit register-config "$HOME/Downloads/pool.json"
~/.local/bin/zfs-fskit register POOL UUID1 UUID2 UUID3 UUID4
~/.local/bin/zfs-fskit inspect POOL
~/.local/bin/zfs-fskit mount-instructions POOL
~/.local/bin/zfs-fskit zpool replace POOL OLD_UUID NEW_UUID
~/.local/bin/zfs-fskit zpool replace POOL OLD_UUID NEW_UUID --confirm-replace
~/.local/bin/zfs-fskit zpool replace POOL OLD_UUID NEW_UUID --finalize
~/.local/bin/zfs-fskit zpool create POOL UUID1 UUID2 UUID3 UUID4 --confirm-create
~/.local/bin/zfs-fskit zpool destroy POOL --confirm-destroy-pool EXPECTED_GUID
```

The CLI also supports `zpool status`, `zpool list`, `zpool scrub`, `zfs list` and
`zfs snapshot POOL@NAME`. Mounted status reports the mount. Scrub and snapshot run
with the pool offline after checking the stored GUID in a separate read-only call.
Creation requires four empty GPT ZFS partitions. Replace and destroy pass the expected
GUID to the device broker. For destroy, use the GUID from `inspect` and ensure all
four members are healthy and offline. Destroy deletes the pool’s data and snapshots.
For a manual `serve` session, eject first, then press Ctrl-C in the serving Terminal
and wait for export.

## Build and distribute

Build from a fresh checkout with Xcode’s macOS 27 SDK, Homebrew and Python 3.
Use the seven local `FSKIT_*` variables in the [signing guide](../packaging/README.md).

```sh
export MACOSX_DEPLOYMENT_TARGET=27.0
./scripts/fskit-build.sh
make check-fskit check-fskit-installer
make clean
make fskit-lab FSKIT_APP_GROUP="$FSKIT_SIGNING_GROUP"
python3 -B scripts/fskit-installer.py --channel development --xcode-archive \
    --build-dir . --output-dir .local-build/installer
```

The development image requires the target Mac in all three signing profiles. The
optional private `Xcode` directory contains the archive and export options for
Xcode’s Developer ID workflow. For direct Developer ID distribution, use matching
Developer ID credentials and `--channel developer-id --notary-profile "$NOTARY_PROFILE"`
with a fresh output directory. This option submits the DMG and staples it after acceptance.
With no notary profile the packager produces an unstapled local build.

For ZIP distribution, staple and verify the submitted installer and its nested
`ZFSFSKit.app` before archiving. Verify the extracted apps again. Distribute the four
localized guides and license notices, and provide the exact matching source revision
or source archive with the release. [Source tree](../../../../../README.md)
