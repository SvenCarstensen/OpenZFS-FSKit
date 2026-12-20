OpenZFS FSKit for Apple Silicon · macOS 27 or later

Install

1. Back up important data to a separate drive. If an FSKit volume is
   already mounted, eject it normally and wait for the pool to export.
2. Open “OpenZFS Installer.app” from the disk image or the extracted
   archive. You can install the app
   alone or include the command-line tools. The Terminal steps below need
   those tools.
3. Open the installed “OpenZFS FSKit” app. Choose “File System Extension
   Settings…” and enable “OpenZFS Filesystem Extension”. You can also find
   it in System Settings → General → Login Items & Extensions → By Category
   → File System Extensions.
4. Open a new Terminal window. If you chose to update PATH, you can type
   zfs-fskit. The full path also works without that option.

    ~/.local/bin/zfs-fskit --help

Move and mount an existing pool

Fully export the pool on the original Mac before connecting the four SSDs
to the target Mac. If macOS prompts you to initialize them, choose “Ignore”.
Copy your private pool.json from the original Mac to your account on the
target Mac, for example to your Downloads folder. If the pool was registered,
look for the file on the original Mac at
~/Library/Application Support/OpenZFS-FSKit/TerraMas/pool.json.

    ~/.local/bin/zfs-fskit register-config "$HOME/Downloads/pool.json"

The command verifies the pool GUID and partition sizes in read-only mode
and creates a fresh private registration. If you have no pool.json, use
the four GPT partition UUIDs in their original slot order instead.

    ~/.local/bin/zfs-fskit register TerraMas UUID1 UUID2 UUID3 UUID4

Replace TerraMas in the examples with your pool name. Once the pool is
registered on this Mac, show the mount instructions.

    ~/.local/bin/zfs-fskit mount-instructions TerraMas

1. Check the pool with ~/.local/bin/zfs-fskit zpool status TerraMas.
2. In the same Terminal window, run the printed sudo command with serve.
   Authorize it as a macOS administrator if prompted. Leave the window open.
3. Wait for “Serving zfs://localhost/TerraMas”. Run the printed mount
   command in a second Terminal window as a regular user. The volume appears
   under Locations in Finder. If it is missing there, open the returned
   mount path with Command-Shift-G. For read-only access, use
   serve-ro and add ro at the end of the mount command.

Eject and export

Close open files and eject the volume in Finder. Once it is unmounted,
press Ctrl-C in the first Terminal window and wait for the pool service to
exit. Run echo $? immediately to check the exit status. Disconnect the
enclosure only after status 0. If the volume is still mounted or the
service reports an error, leave the SSDs connected.

Limits

This experimental release supports only this project's RAIDZ1 pools. A
physical pool requires four eligible SSDs in the supported TerraMaster
enclosure. With one missing
member, the direct broker supports status and serve-ro only. Physical SSD
replacement is not yet available. RAIDZ1 is no substitute for backups.
The zpool and zfs shortcuts support the commands shown by zfs-fskit --help.
For a mounted pool, status shows the mount without checking pool health.
Scrub and root dataset snapshots require an unmounted volume and a
stopped pool service.
An existing command earlier on PATH takes priority when called by name.

Development build (Development)
All three embedded Apple Development provisioning profiles must authorize
the target Mac (app, file system extension, and pool service).

Licenses are in Contents/Resources/Licenses inside the app bundle.
