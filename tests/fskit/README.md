# FSKit verification on Apple Silicon

The development build ran on arm64 macOS 27.2.1 using the macOS 27.3 SDK.
The suite uses disposable 96 MiB and 128 MiB regular files on APFS. It needs no system
mount, raw device access, kext, root privileges or signing identity.

Run `./scripts/fskit-build.sh` and `make check-fskit` at the repository root.
The second command creates fresh data under `.local-build/` on each run.

| Test | Result | What was verified |
| --- | --- | --- |
| [Pool](test_pool.c) | Passed | RAIDZ1 with four file leaves, snapshots, clean scrub, replacement and reimport in a new process |
| [Recovery](test_pool.c) | Passed | 512 KiB compared byte for byte after clearing the data region of one leaf and separately after losing one whole image |
| [Import restrictions](test_pool.c) | Passed | Duplicate and nonempty images rejected on creation. A pool with the same name and geometry but the wrong marker was rejected on import and recovery |
| [Filesystem](test_mutations.c) | Passed | Sparse writes, shrink and re-extension, cross-directory rename, hard links, a 1023-byte symbolic link, deferred deletion and reimport |
| [Callback unit tests](test_frontend.m) | Passed | Read-only enforcement, invalid URLs, partial I/O, handle lifetime, injected sync failures, forced deactivation |
| [Transport](test_remote.c) | Passed | Peer session, protocol bounds, stale handles, 524,307 bytes verified across replacement and subsequent recovery |
| [Volume integration](test_volume.m) | Passed | Objective-C probe, load, activate, create, write, read, remove and unload against the running pool service |
| [Fixed-size images](test_sized.py) | Passed | Allocation and rollback, unchanged digests across read-only import, service drain, replacement and recovery |
| [File CLI](test_sized.py) | Passed | Multi-chunk transfer across restart, digest check, collision and invalid-path handling, read-only download |
| [Activator](test_activator.m) | Passed | Image selection, external service access, read-only negotiation and simulated mount lifecycle including busy unmount |
| [SSD selection](test_ssds.py) | Passed | Synthetic APFS inventory, volume identity, physical separation, file permissions and explicit private socket |
| [Local wrapper](test_local.py) | Passed | Private configuration, client and service arguments, directory permissions and simulated socket handling |
| [Packaging](test_package.sh) | Passed | Simulated profiles, ad-hoc code signatures, detection of a changed device opener, relocated application and helper I/O |

A separate restart check ended the foreground service abruptly after the
client had synchronized and exited. A new process on a fresh socket imported
the same images, verified the payload and completed a scrub. This covers one
post-sync interruption. It does not establish power-loss safety, recovery
during a resilver or durability of unsynchronized writes.

## Direct device tests

The [disk selector](test_disks.py) uses simulated inventories in the
standard suite. The [disk pool test](test_disk_pool.c) links a test-only
macOS library to simulate four 4 KiB devices backed by new private files.
It checks descriptor identity, alignment, refusal to overwrite existing
data, and reimport after the simulated devices are reordered and renumbered.
It omits each of the four members in turn, reads back 131,083 bytes,
and counts writes and requests to the missing device during each
read-only session. The app, service and device opener have no dependency
on that test library.

The optional target below attaches four temporary GPT disk
images, uses the macOS raw character devices and requires no administrator
privileges. Run it from an in-tree build. Its images are disposable.

```sh
make check-fskit-disks
```

A separate integration run on four raw HDI partitions created a RAIDZ1 pool
with disk vdevs and 4 KiB alignment. It wrote 8,388,670 bytes, exported,
scrubbed, imported read-only, verified all bytes, and then removed the test
file on a writable import. The broker refused duplicate UUIDs, a second
active session, and an attempt to overwrite the pool. Reversing UUID order
preserved the correct topology. SHA-256 digests of all four images were
unchanged across read-only operations and rejected writes.

The automated virtual disk lifecycle test also passed after disconnecting
and reattaching the images in reverse order. With one image detached, it
read the same payload from the three survivors. The service refused writes
and the image digests stayed unchanged. The test reattached all four,
removed its test payload and detached all image devices.

## Signed development build

In a separate local check, Apple Development profiles for the host, module
and pool service authorized this Mac and the same signing certificate.
The three binaries used a concrete team-prefixed macOS App Group.
Code signature and embedded profile checks passed. After the signed
host launched, FSClient listed the extension. The signed pool service
used its default App Group socket to accept a 524,307-byte test write.
A second read-only session verified the payload and refused mutations.
After a restart, a new signed service test wrote 8,388,665 bytes and a
text file, scrubbed the pool and verified both files after a read-only
reimport. All four image digests stayed unchanged during this read-only
session.

A separate manual test mounted a pool backed by four temporary regular
files through FSKit using the installed Apple Development-signed build.
`FileManager` with `.skipHiddenVolumes` listed one visible test volume.
`open -R` succeeded. The Finder check was limited to the command result.
After export and read-only reimport, all 1,048,591 bytes matched. File
creation returned `EROFS`, and the SHA-256 digests of all four files
were unchanged.
The read-only mount also rejected writes with a writable pool service.

## Physical RAIDZ1 and Finder

A separate signed development run used four physical 2 TB USB SSDs with
one ZFS partition per drive, 4 KiB alignment and a single RAIDZ1 vdev.
It wrote and read 33,554,449 bytes through FSKit. After export and a
read-only reimport the payload matched and a write returned `EROFS`.
A subsequent writable import removed the test file. The scrub completed
without repairs, with all four devices online and zero read, write or
checksum errors. Finder reported one mounted pool with about 5.67 TB
available. Its Locations entry and eject control were verified separately
in the Finder sidebar. This test did not interrupt power, replace a
physical member or exercise reconnection after a reboot.

Run `make check-fskit-installer` for the separate Swift and packaging
checks. They use mock inventories and a disposable home directory.
The activator tests mock Finder's volume list, including duplicate entries,
conflicts, failed lookups, and a mount change during registration.

The arm64 installer was also signed with Developer ID through Xcode.
The host, extension and service profiles authorized all devices. The
installer and nested host both passed ticket validation and Gatekeeper
after a ZIP round trip. A separate local harness ran the installation
transaction twice with the signed payload in a temporary home. It verified
all seven command links, a single PATH entry and the installed signatures.
The harness simulated an idle system. The actual installer preflight on
the active system correctly blocked replacement in all four languages.
These checks do not cover installation and activation on a second Mac.

## Optional signed mount test

Launch only the installed signed app and enable its extension using the
[packaging guide](../../cmd/os/macos/ZFSFSKit/packaging/README.md#apple-development-or-developer-id-signing).
Stop any existing service using the same App Group. Run the test as your
normal user and pass the installed app path. The test verifies the Apple
signature and the exact enabled extension path reported by FSClient.

```sh
python3 -B tests/fskit/test_signed_mount.py "$HOME/Applications/ZFSFSKit.app"
```

This opt-in test creates four temporary 128 MiB regular files beneath
`.local-build`. It mounts the pool through FSKit, writes and syncs a
payload, verifies it, then unmounts and exports the pool. It reimports the
pool read-only, verifies the same bytes and requires file creation to fail
with `EROFS`.

The test checks the mount identity before a direct unmount. It uses
`diskutil unmount` without `force` only after `EPERM` or `EACCES` and a
second identity check. It confirms that the mount is gone
before exporting. If cleanup is blocked, the test reports the retained
directory and any running helper PID. Close open files and unmount the
test volume normally before stopping the helper. Wait for export before
deleting the test directory.

## Coverage limits

The callback tests invoke FSKit directly. The in-process volume test
supplies the task options and mutable buffer. The signed mount checks
cover macOS mount and file APIs with disposable files. Independent
OpenZFS compatibility and production safety remain unverified.
Direct writes require all four members. Three-member imports allow
read-only access. The destructive failure and replacement tests cover
file vdevs only.
The SDK reports deprecated FSKit Operations protocols. The build retains
them for the existing block-resource client. This is a development result.
