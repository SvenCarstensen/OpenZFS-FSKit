#!/bin/sh
# SPDX-License-Identifier: CDDL-1.0
set -eu
umask 077
cd "$(dirname "$0")/../.."
mkdir -p .local-build
fixture=$(mktemp -d .local-build/menu-tests.XXXXXXXX)
cleanup() {
    rm -f "$fixture/test-menu"
    rmdir "$fixture"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

installer=cmd/os/macos/ZFSFSKit/installer
xcrun swiftc -parse-as-library -swift-version 6 -warnings-as-errors \
    -target arm64-apple-macos27.0 "$installer/EngineStrings.swift" \
    "$installer/menu/PoolState.swift" "$installer/menu/Sessions.swift" \
    "$installer/menu/Actions.swift" \
    tests/fskit/test_menu.swift -o "$fixture/test-menu"
"$fixture/test-menu"
