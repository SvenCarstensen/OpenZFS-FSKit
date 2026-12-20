OpenZFS FSKit for Apple Silicon · macOS 27 or later

Install

Open “OpenZFS Installer.app” from the disk image or the extracted archive. The app
includes the menu bar icon. The command-line tools are optional.

Open the installed “OpenZFS FSKit” app. Choose “File System Extension Settings…”
and enable “OpenZFS Filesystem Extension”. You can also find it in System Settings →
General → Login Items & Extensions → By Category → File System Extensions. If the
menu bar icon is missing, open the installed app again.

Move and mount an existing pool

1. Fully export the pool on the original Mac, then connect the four SSDs to the
   target Mac. If macOS prompts you to initialize them, choose “Ignore”.
2. Copy your private pool.json to the target Mac. On the original Mac it is in
   ~/Library/Application Support/OpenZFS-FSKit/POOL/pool.json, where POOL is the pool name.
   From the OpenZFS menu bar icon, choose “Register existing pool…”, select the file,
   and click “Register”.
3. Wait for registration to complete successfully. Select your pool in the menu and
   choose “Mount…”. The volume appears under Locations in Finder. You can also use
   “Open in Finder” or press Command-Shift-G and enter the path shown in Terminal.

Terminal opens for registration, mounting, and maintenance. If prompted, authorize
the action as a local Mac administrator. Keep the window open until the operation
completes successfully. For a mounted pool, keep it open until the export is complete.

Close open files and eject the volume in Finder or choose “Eject…” in the pool menu.
This ends a session started from the menu and exports the pool automatically. Wait
for Terminal to report a successful export before disconnecting the enclosure.
Eject any other active ZFS volume before mounting.

Maintenance and SSD replacement

A red dot on the menu bar icon means a pool needs attention. Check “Details and drives…”
in the pool menu. Before maintenance, eject the volume and wait for export. The menu
can check status, run a scrub, and create snapshots of the root dataset.

Have a current, independent backup. Power off the TerraMaster enclosure before swapping
drives. Replace exactly the failed SSD and leave it disconnected. The replacement needs
a blank GPT ZFS partition at least as large as the old one. Choose “Rebuild on replacement
SSD…” and select the replacement partition. “Check only” reads the drives. To begin the
rebuild and subsequent scrub, choose “Rebuild…” and type the pool name to confirm. Keep
the enclosure connected, the Mac powered on, and Terminal open until success is reported.

If a completed rebuild still shows “Replacement pending”, choose “Finalize replacement…”.
This checks the pool in read-only mode and updates the registration only after confirming
a healthy pool and a completed, error-free scrub. A rebuild does not resume automatically
after a power or process failure. If the check fails, keep the drives connected and resolve
the problem before attempting any further writes.

“Create RAIDZ1 pool…” uses four unused, prepared GPT ZFS partitions. “Destroy pool…”
requires four healthy members and a fully unmounted and exported pool. It deletes all
pool data and snapshots. Type the pool name to confirm.

Optional Terminal commands

If you installed the command-line tools, these full paths work without a PATH change.
Replace POOL and the UUIDs with your own values.

    ~/.local/bin/zfs-fskit --help
    ~/.local/bin/zfs-fskit register-config "$HOME/Downloads/pool.json"
    ~/.local/bin/zfs-fskit register POOL UUID1 UUID2 UUID3 UUID4
    ~/.local/bin/zfs-fskit mount-instructions POOL

If you have no pool.json, use “register” with the four GPT partition UUIDs in slot order.
For a manual session, run “~/.local/bin/zfs-fskit zpool status POOL” and the printed
“serve” command in the first Terminal window. Wait for “Serving zfs://localhost/POOL” and run the printed mount command in a
second window as a regular user. For read-only access, use “serve-ro” and append “ro” to
the mount command. Eject in Finder, then press Ctrl-C in the first window and wait for
the export. Run “echo $?” immediately and disconnect the enclosure only after status 0.

    ~/.local/bin/zfs-fskit zpool replace POOL OLD_UUID NEW_UUID
    ~/.local/bin/zfs-fskit zpool replace POOL OLD_UUID NEW_UUID --confirm-replace
    ~/.local/bin/zfs-fskit zpool replace POOL OLD_UUID NEW_UUID --finalize
    ~/.local/bin/zfs-fskit zpool create POOL UUID1 UUID2 UUID3 UUID4 --confirm-create
    ~/.local/bin/zfs-fskit inspect POOL
    ~/.local/bin/zfs-fskit zpool destroy POOL --confirm-destroy-pool EXPECTED_GUID

The first “replace” command checks in read-only mode. The confirmation starts the rebuild,
and “--finalize” checks completion of a pending replacement. “inspect” shows the local
registration and its “guid” field is the value for EXPECTED_GUID.

Limits

This experimental release supports this project’s RAIDZ1 pools on eligible SSDs in the
supported TerraMaster enclosure. Rebuild supports one missing member. RAIDZ1 is no
substitute for backups. For a mounted pool, “zpool status” shows the mount without
checking pool health. The CLI supports the commands listed in its help.

Development build (Development)
All three embedded Apple Development provisioning profiles must authorize the target Mac.
These are the profiles for the app, file system extension, and pool service.

Licenses are in Contents/Resources/Licenses inside the app bundle.
