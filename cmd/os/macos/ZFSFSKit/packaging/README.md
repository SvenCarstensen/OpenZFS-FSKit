# Packaging the macOS FSKit application

For an installer with a language picker, per-user installation, Terminal
commands and an Xcode export archive, follow the
[installer build guide](../installer/README.md).

Run the packager from a configured FSKit build with the macOS toolchain,
Python 3, and the Homebrew libraries used by the build. The packager reads
the outputs of `make fskit-lab`. It copies code into a fresh staging
directory, relocates linked Homebrew dylibs, signs each item from the
inside out and publishes the verified application. Use a fresh output
directory for each build.

- `Contents/MacOS/ZFSFSKitActivator` is the host executable.
- `Contents/Extensions/ZFSFSKit.appex` is the ExtensionKit filesystem module.
- `Contents/Helpers/zfs-fskit-pool.app` wraps the pool service and its profile.
  Its `Contents/MacOS` directory holds both `zfs-fskit-pool` and the
  `zfs-fskit-disks` device opener.
- `Contents/Frameworks` holds the shared Homebrew dylibs. Each loader uses
  paths relative to its own location.

The host bundle ID defaults to `org.openzfsonosx.filesystems.zfs`.
`--bundle-id` sets the host ID to one owned by the signing team. The
extension ID uses the `.fsext` suffix and the helper uses `.pool`.

## Local ad-hoc verification

```sh
./scripts/fskit-build.sh
./scripts/fskit-package.sh --mode adhoc --build-dir . \
    --output-dir .local-build/package-test
./tests/fskit/test_package.sh .
```

Ad-hoc signatures cover the bundle shape and bundled code. In this mode
the filesystem extension carries only the App Sandbox entitlement.
The test verifies signatures and moves a copy of the app to a path with
spaces. It then starts the bundled service on an isolated socket and
verifies reads and writes to a four-image fixture. It checks the device
opener's signature and verifies that replacing it breaks the enclosing
signatures. macOS authorizes the App Group and FSKit capabilities
separately during signed deployment.

## Apple Development or Developer ID signing

Use the corresponding macOS profiles for three explicit App IDs. Every
profile must authorize the same concrete App Group and signing certificate.
For a registered `group.<name>` identifier, each profile's App Groups
allowlist must include that exact identifier. For a macOS
`<TEAM_ID>.<reverse-DNS name>` identifier, use the exact signing Team ID
as the prefix. Each profile may list the concrete identifier or the
literal `<TEAM_ID>.*` entry. Pass the concrete identifier to both
`--app-group` and `FSKIT_APP_GROUP`. The app's entitlement contains that
concrete identifier.
[App Groups on macOS](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)

The extension requires `com.apple.developer.fskit.fsmodule`
and the host needs `com.apple.developer.fskit.mount` for the FSClient mount
API. Apple's macOS capabilities table lists FSKit Module. Availability of
the host mount entitlement depends on the Apple-issued host profile.
[FSClient mount API](https://developer.apple.com/documentation/fskit/fsclient/mountsinglevolume%28resource%3Abundleid%3Aoptions%3Acompletionhandler%3A%29)
· [macOS capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)

Set these variables in the local signing shell before running the commands.
`FSKIT_SIGNING_IDENTITY` is the 40-digit certificate fingerprint shown by
`security find-identity -v -p codesigning`. Use an Apple Development
identity with Mac Development profiles or a Developer ID Application
identity with Developer ID profiles. Keep identity details and profile
files local.

```sh
set -- --mode signed \
    --bundle-id "$FSKIT_SIGNING_BUNDLE_ID" \
    --team-id "$FSKIT_SIGNING_TEAM" \
    --identity "$FSKIT_SIGNING_IDENTITY" \
    --app-group "$FSKIT_SIGNING_GROUP" \
    --host-profile "$FSKIT_HOST_PROFILE" \
    --extension-profile "$FSKIT_EXTENSION_PROFILE" \
    --service-profile "$FSKIT_SERVICE_PROFILE"

./scripts/fskit-package.sh "$@" --check-profiles
make fskit-lab FSKIT_APP_GROUP="$FSKIT_SIGNING_GROUP"
./scripts/fskit-package.sh "$@" --build-dir . --output-dir .local-build/package-signed
```

Preflight checks the local profile payloads before any build or signing.
The signed bundle embeds the profiles and claims the matching Team ID,
explicit App ID and App Group. The extension runs in App Sandbox. The
pool service runs as the current user with access to selected image
files or inherited device descriptors. Keep the App Group name short
enough for the platform's Unix socket path limit under
`~/Library/Group Containers`.

The package step checks the generated entitlements, Apple signing
certificate type, Team ID and code integrity. macOS checks the profiles
and entitlements when running the code. Development profiles require a
registered Mac. Developer ID signing requests Apple's secure timestamp.
For wider Developer ID distribution, submit and staple the separately
built app for notarization before deployment.
[Provisioning profiles](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)
· [Developer ID signing](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/)

Install the signed app and launch only the installed copy. Choose
**File System Extension Settings…** in the app or open
**System Settings → General → Login Items & Extensions → By Category → File System Extensions**.
Enable **OpenZFS Filesystem Extension** there.
The operating system must authorize the signed extension and accept its
mount before Finder can open the volume.
[Apple FSKit example](https://developer.apple.com/documentation/fskit/building-a-passthrough-file-system)

## Direct-device pool service

For a signed Finder-connected session, use the device opener in the
verified app bundle. Keep the two executables together in the bundle.

```text
ZFSFSKit.app/Contents/Helpers/zfs-fskit-pool.app/Contents/MacOS/zfs-fskit-disks
```

Validate the four GPT partition UUIDs using the device guide.
[Direct-device guide](../../../../../tests/fskit/DISKS.md)

Start the bundled opener from Terminal for the existing pool with
`serve-ro POOL UUID1 UUID2 UUID3 UUID4`, or use `serve` for a writable
session. The opener can receive the explicit elevation described in the
device guide. It drops elevated privileges before executing its sibling
pool service. Use an app bundle from a trusted location for any elevated
invocation.

Leave `--socket` unset for a Finder-connected session so the signed service
uses the App Group socket. The opener has its own signature, links only
macOS system libraries, and carries no entitlements. Its nested signature
is sealed by the service bundle, which holds the App Group profile.
[Apple guidance on nested code](https://developer.apple.com/library/archive/technotes/tn2206/_index.html)
