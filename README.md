# OpenZFS on macOS with FSKit

This experimental branch adds a user-space RAIDZ1 service and a writable
FSKit client to the [upstream FSKit prototype](https://github.com/openzfsonosx/openzfs-fork/tree/820288f3131f5aeb4782063f6324fb77db827b03).
It runs the OpenZFS storage engine in an ordinary process on Apple Silicon.

**Use only disposable test data.** The writable path accepts four private
regular files. Each image created by the CLI has a logical size of 128 MiB.
The original block-device path stays read-only. There is no supported way
to use this branch as a raw SSD array. Four images on one physical disk
cannot protect against failure of that disk.

## Build and test

Use an Apple Silicon Mac, Xcode with the macOS 27 SDK, Homebrew, and a short,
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

Each maintenance command imports and exports the pool. Even `status` performs
a writable import. Stop the foreground service before maintenance.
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

## Architecture and safety boundaries

- [Pool code](cmd/os/macos/zfsd/fskit_pool.c) validates labels and the
  four-member, single-parity topology. Each supplied label must carry the
  `openzfs-fskit-lab-v1` pool comment before import. This prevents accidental
  selection of an unrelated pool. A comment cannot authenticate an image.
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

The SDK build alone does not grant FSKit privileges. For a signed deployment
the extension and service need the same developer-owned
[App Group](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups).
Replace the sample identifiers in both entitlement templates under
`cmd/os/macos/ZFSFSKit/` and set `FSKIT_APP_GROUP` to the matching value
when building both binaries. The extension requires the FSKit module
entitlement and App Sandbox. The optional macOS 27 activator uses the
FSClient mount API and requires the corresponding mount entitlement.
The extension ignores `ZFS_FSKIT_SOCKET`. Both peers use the group container
for signed operation. The build does not package or sign Homebrew libraries.

Production use needs independent on-disk compatibility testing, real
device arbitration, crash and power-loss tests, full attribute and ACL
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
