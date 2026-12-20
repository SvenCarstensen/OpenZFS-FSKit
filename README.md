# OpenZFS on macOS with FSKit

This experimental branch adds a user-space RAIDZ1 service and a writable
FSKit client to the [upstream FSKit prototype](https://github.com/openzfsonosx/openzfs-fork/tree/820288f3131f5aeb4782063f6324fb77db827b03).
It runs the OpenZFS storage engine in an ordinary process on Apple Silicon.

**Use only disposable test data.** The service supports a RAIDZ1 pool
using either four private files or four dedicated GPT partitions.
[Direct disk mode](tests/fskit/DISKS.md) creates disk vdevs with 4 KiB
alignment, without APFS or image files on the SSDs. The separate
[APFS workflow](tests/fskit/SSDS.md) reserves one file on each volume.
Four files on a single disk share one failure domain. Even separate SSDs
in the same enclosure share power and a USB connection.

## Graphical installer for Apple silicon

The [installer](cmd/os/macos/ZFSFSKit/installer/README.md) includes the host,
FSKit extension, pool service, menu bar app and optional Terminal commands.
It requires macOS 27 or later. It selects German, English, French or Spanish
from the preferred system languages, with English as the fallback.
The installer does not partition drives. The `zpool` and `zfs` shortcuts
cover a subset of the upstream commands for pools created by this branch.

The menu starts after installation and when you open the installed host.
Use it to register an existing pool, connect it in Finder, eject it, inspect
members and run offline maintenance. Leave the session's Terminal open
until export completes. The red dot flags missing members, inconsistent
registrations, pending replacements and failed operations. Menu-managed
connections also report live pool health. A fully disconnected, unmounted
enclosure alone does not trigger a warning.

Pool creation requires four prepared partitions. Creation, replacement
and pool destruction prompt for the pool name. The menu does not set up
a login item or a privileged background daemon.

## Build and test

Use an Apple Silicon Mac, Xcode with the macOS 27 SDK, Homebrew, Python 3.9 or later and a short,
writable source path. The local test socket path must fit in 103 bytes.
Run these commands from the repository root as an ordinary user.

```sh
brew install autoconf automake libtool gawk coreutils gnu-sed gettext openssl@3 pkgconf
./scripts/fskit-build.sh
make check-fskit
```

The build selects `--with-config=user --enable-fskit`. It builds the local
service, clients, tests and an extension bundle for development.
It does not install a driver, register the extension, mount a volume or
change boot security. Autotools may refresh tracked files under `config/`.
Use a fresh checkout for reproducible builds.

See [test results and coverage limits](tests/fskit/README.md).
The [test runner](tests/fskit/run.sh) creates its own images under
`.local-build/`. It verifies the pool topology, root dataset, snapshots,
scrub results, replacement, recovery, and file operations across independent
processes. One test destroys the data region of a single generated member
while preserving its labels. Another removes an entire member from the
fixture. The tests compare the recovered data with synthetic payloads.

Two tests exercise the Objective-C callbacks. One uses a simulated backend
to inject errors. [The other](tests/fskit/test_volume.m) calls the URL and
volume entry points with a live service, real OpenZFS and stand-ins for
the options and mutable buffer supplied by FSKit. A system mount and Finder
access still need testing on a signed development installation.

## Direct block devices

Run the optional integration tests on a Mac where attaching disposable HDI
images is appropriate. This target uses the ordinary account and creates
four GPT member images and a replacement image.

```sh
make check-fskit-disks
```

For physical media, read the [device guide](tests/fskit/DISKS.md).
For writable access, select four distinct unmounted TerraMaster USB SSDs
by partition UUID. The physical workflow invokes a small opener through
sudo. It links only system frameworks, opens the selected character
devices with exclusive locks and permanently drops privileges before
executing the pool service. Keep the executable and its build directory
under trusted control. Avoid running the pool service itself as root.

The service obtains Disk Arbitration claims and verifies the open devices
against the live IORegistry. Creation requires explicit confirmation
and zeroed label areas. Writable import checks the pool read-only first,
including its topology and the marker in the metadata object set.
Device cache flush must succeed under the service account.

If one member of an exported pool is missing, substitute a single
`-` for its UUID in `status` or `serve-ro`. The three survivors must
be readable and distinct. The service validates their labels, locates
the missing member by GUID and opens the pool read-only. Copy the data
out before attempting repairs. Normal writable sessions require four
healthy members. With the volume ejected and the pool exported, use
the menu or `zpool replace POOL OLD_UUID NEW_UUID` to check a single
replacement without writing. The new ZFS partition must be empty and
at least as large as the missing member. A separately confirmed rebuild
waits for resilvering and a scrub, then verifies a fresh read-only import.
A persistent storage error can suspend I/O. Recovery after a crash during
replacement may require manual intervention.

## Try a disposable pool

The CLI creates images exclusively. Supply absolute paths to new files.
Keep these paths and their directory private. A failed operation may leave
new files behind for inspection. Use a fresh directory for another run.

```sh
umask 077
mkdir -p .local-build
lab=$(mktemp -d "$PWD/.local-build/demo.XXXXXX")
set -- "$lab/1" "$lab/2" "$lab/3" "$lab/4"
./zfs-fskit-pool create fskit_lab "$@"
./zfs-fskit-pool status fskit_lab "$@"
./zfs-fskit-pool snapshot fskit_lab "$@" before
./zfs-fskit-pool scrub fskit_lab "$@"
./zfs-fskit-pool replace fskit_lab "$@" 2 "$lab/5"
set -- "$1" "$lab/5" "$3" "$4"
./zfs-fskit-pool status fskit_lab "$@"
```

Each maintenance command imports and exports the pool. Status opens the
images read-only and reports RAIDZ alignment, scan results and dataset space
in bytes. Stop the foreground service before maintenance.
`replace` takes a one-based slot and a new filename. It waits for the
resilver and verifies the final topology. The old file is left in place.
To recover an exported pool with exactly one missing member, pass a dash
for that member and supply a new replacement path.

```sh
# For the example above, only if member 3 has actually been lost
./zfs-fskit-pool recover fskit_lab "$1" "$2" - "$4" "$lab/6"
set -- "$1" "$2" "$lab/6" "$4"
./zfs-fskit-pool scrub fskit_lab "$@"
```

To run the local protocol tests manually on a fresh, empty test pool, start
the service with an explicit test endpoint. The fixture name must be
`fskit_lab`. Stop it with Ctrl-C after the test client exits.

```sh
export ZFS_FSKIT_SOCKET="$lab/s"
./zfs-fskit-pool serve fskit_lab "$@"
```

From another shell in the build directory, set `ZFS_FSKIT_SOCKET` to the
same absolute socket path. Run `./fskit-remote-test write` once, then
`./fskit-remote-test verify`. The client creates test data and expects a
specific directory layout.

## Reserved images and local file transfer

The basic create command makes four sparse 128 MiB fixtures. For larger
files, append `-sized` to `create`, `replace` or `recover` and add a final
size in MiB per new image. These operations require persistent preallocation
and check allocated blocks. A new sized pool uses 4 KiB alignment (ashift 12).
Leave free space on the backing volumes for APFS and copy-on-write metadata.
The low-level CLI allows all four files on one volume for local testing.
Use the [SSD selector](tests/fskit/SSDS.md) to enforce physical separation.
The [local wrapper](tests/fskit/LOCAL.md) can reuse private member references.

For a service running on a private socket, a second terminal can use the
same absolute `ZFS_FSKIT_SOCKET` path to access regular files directly in
the root dataset without a Finder mount. For example, with a writable
service started as above, use a separate disposable fixture for these commands.

```sh
./zfs-fskit-files put fskit_lab ./README.md sample.md
./zfs-fskit-files ls fskit_lab
./zfs-fskit-files get fskit_lab sample.md ./sample-copy.md
cmp ./README.md ./sample-copy.md
```

Only file contents are copied. Use paths without symlinks. Existing names
are never overwritten. Inspect partial destinations after an error.
Listings escape control characters, non-ASCII bytes and backslashes.
For read-only sessions use `serve-ro` in place of `serve`. The client and
service negotiate read-only mode, the service refuses mutations, and the
pool and descriptors are opened read-only. On SIGTERM or Ctrl-C the service
stops accepting connections, waits for the current client to disconnect
and exports the pool.

## Finder visibility

The macOS host offers two ways to mount an existing pool. Both require
a [signed installation](cmd/os/macos/ZFSFSKit/packaging/README.md).

- **Running pool service** connects to a service you started separately.
  For direct disks, run the bundled device opener with the default App Group
  socket. Enter the pool name in the app. A successful FSKit mount presents
  one volume in Finder while the underlying GPT partitions stay unmounted.
  The app defaults to read-only and respects the service's read-only mode.
  Unmounting the volume leaves that service running. Stop it separately
  and wait for export before disconnecting any device.
- **Image files** starts the bundled helper with the four selected images.
  The app stops its own helper after unmounting the pool.

A mounted file pool and its four underlying APFS volumes are distinct mounts.
To show only the pool in Finder, first verify the signed host works, unmount
the pool and wait for export. The underlying volumes can then be individually
remounted using `diskutil mount nobrowse` with each APFS volume UUID.
A normal remount restores visibility. Never eject a backing volume from an
active pool. The scripts do not change global Finder preferences, automatic
mount rules or the visibility of any drive.

## Architecture and safety boundaries

- [Pool code](cmd/os/macos/zfsd/fskit_pool.c) validates labels and the
  four-member, single-parity topology. File and disk pools have different
  markers that guard against accidental imports. A marker does not
  authenticate untrusted media.
  The service keeps an exclusive lock on each
  image, rejects symlinks, aliases, and non-private files, and supplies
  duplicated descriptors to libzpool through an FSKit-only hook. A path
  found in pool metadata cannot grant access to another file.
- [The service](cmd/os/macos/zfsd/fskit_service.c) runs in the foreground
  without root privileges. It serves one root dataset to one client at a
  time. The Unix socket requires a private parent directory and peers with
  the same effective user ID. Any process of that user with access to the
  socket is trusted. The protocol exposes file operations on known handles.
  Pool management and device selection are local CLI operations. A broken
  connection invalidates its handles. Normal unmount can report a sync error
  until forced deactivation. Operations are never replayed on another pool.
- [The ZPL bridge](cmd/os/macos/ZFSFSKit/zfs_fskit.c) implements create,
  lookup, enumeration, read, write, truncate, rename, links, unlink, reclaim
  and sync. It checks pool identity and file membership before mutation.
  The service uses its own credentials for new files. It supports the
  case-sensitive, unencrypted root dataset created by this tool.
- [The extension](cmd/os/macos/ZFSFSKit/ZFSFileSystem.m) routes an explicit
  `zfs://localhost/<pool>` resource to the local client. The URL cannot
  select a network host, port or filesystem path. A block resource continues
  to use an embedded read-only engine. The legacy `zfsd` ioctl bridge is
  outside this workflow.

## Signing and remaining work

The [packager](cmd/os/macos/ZFSFSKit/packaging/README.md) bundles the
host, FSKit module, service, device opener and required Homebrew dylibs. Ad-hoc signing
supports local integrity checks and testing the packaged helper.
A system mount requires Apple-issued profiles for the three targets,
a common App Group and the host mount and extension module entitlements.
The signed extension ignores `ZFS_FSKIT_SOCKET` and uses its App Group.

Production use needs independent on-disk compatibility testing, real
hardware failure testing, power-loss tests, full attribute and ACL
semantics, extended attributes, multi-user access checks, multiple datasets,
and deployment tests. The prototype has no zvol publication, background
fault-monitoring service or general-purpose `zpool`/`zfs` compatibility.
Use only trusted images generated by this build. A malformed filesystem
may still trigger libzpool assertions.

## Upstream and licensing

The [original branch notes](https://github.com/openzfsonosx/openzfs-fork/blob/820288f3131f5aeb4782063f6324fb77db827b03/README.md)
document the initial FSKit read-only prototype and its integration findings.
OpenZFS is released under the CDDL. See [NOTICE](NOTICE), [LICENSE](LICENSE)
and [COPYRIGHT](COPYRIGHT). UCRL-CODE-235197.
