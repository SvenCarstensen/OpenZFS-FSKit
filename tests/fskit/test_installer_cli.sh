#!/bin/bash
# SPDX-License-Identifier: CDDL-1.0

set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd -P)
build="$repo/.local-build/cli-dev"
mkdir -p "$build"
fixture=$(mktemp -d "$build/test.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT

export TERRACLI_TEST_HOME="$fixture/home"
export TERRACLI_TEST_SUDO="$fixture/mock-sudo"
export TERRACLI_TEST_DISKUTIL="$fixture/mock-diskutil"
export TERRACLI_TEST_MOUNTS='[]'
export TERRACLI_TEST_MODE=valid
export TERRACLI_TEST_LOG="$fixture/calls"
export TERRACLI_TEST_INVENTORY="$fixture/devices.plist"
export TERRACLI_TEST_GUID=18446744073709551614
export TERRACLI_TEST_HEALTH=ONLINE

app="$fixture/Relocated ZFSFSKit.app"
helpers="$app/Contents/Helpers"
pool_tools="$helpers/zfs-fskit-pool.app/Contents/MacOS"
cli_tools="$helpers/FSKitCLI"
cli="$cli_tools/zfs-fskit"
bin="$TERRACLI_TEST_HOME/.local/bin"
base="$TERRACLI_TEST_HOME/Library/Application Support/OpenZFS-FSKit"
config="$base/testpool/pool.json"
export TERRACLI_TEST_BROKER="$pool_tools/zfs-fskit-disks"
mkdir -m 700 "$TERRACLI_TEST_HOME"
mkdir -p "$pool_tools" "$cli_tools" "$app/Contents/MacOS" "$bin"

source="$repo/cmd/os/macos/ZFSFSKit/installer/cli/TerraCLI.swift"
/usr/bin/xcrun swiftc -target arm64-apple-macos27.0 -warnings-as-errors "$source" -o "$fixture/production"
/usr/bin/xcrun swiftc -target arm64-apple-macos27.0 -warnings-as-errors -DTESTING "$source" -o "$cli"

cat > "$TERRACLI_TEST_SUDO" <<'STUB'
#!/bin/bash
set -eu
[[ "$1" == -- && "$2" == "$TERRACLI_TEST_BROKER" ]]
shift
exec "$@"
STUB

cat > "$TERRACLI_TEST_DISKUTIL" <<'STUB'
#!/bin/bash
set -eu
[[ "$#" == 2 && "$1" == list && "$2" == -plist ]]
exec /bin/cat "$TERRACLI_TEST_INVENTORY"
STUB

cat > "$TERRACLI_TEST_BROKER" <<'STUB'
#!/bin/bash
set -eu
case "${1:-}" in
  status|snapshot|scrub)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "${7:-}" >> "$TERRACLI_TEST_LOG"
    ;;
  *) printf '<%s>\n' "$@"; exit 0 ;;
esac
if [[ "$1" == status ]]; then
    case "$TERRACLI_TEST_MODE" in
      malformed) printf 'invalid\n'; exit 0 ;;
      failed) exit 7 ;;
    esac
    printf '%s guid=%s RAIDZ1\n' "$2" "$TERRACLI_TEST_GUID"
    printf 'root  %s read=0 write=0 checksum=0\n' "$TERRACLI_TEST_HEALTH"
    printf '  raidz  ONLINE read=0 write=0 checksum=0\n'
    printf 'dataset available_bytes=1024 used_bytes=513\n'
fi
STUB

for helper in "$cli_tools/zfs-fskit-files" "$pool_tools/zfs-fskit-pool" "$app/Contents/MacOS/ZFSFSKitActivator"; do
    cat > "$helper" <<'STUB'
#!/bin/bash
printf '[%s]\n' "$0"
if [[ $# -gt 0 ]]; then printf '<%s>\n' "$@"; fi
STUB
    chmod +x "$helper"
done
chmod +x "$TERRACLI_TEST_SUDO" "$TERRACLI_TEST_DISKUTIL" "$TERRACLI_TEST_BROKER"

ln -s "$cli" "$fixture/wrapper"
for name in zfs-fskit zpool zfs zfs-fskit-disks zfs-fskit-pool zfs-fskit-files zfs-fskit-host; do
    ln -s "$fixture/wrapper" "$bin/$name"
done
export PATH="$bin:$PATH"

uuid1=AAAAAAAA-0000-0000-0000-000000000001
uuid2=AAAAAAAA-0000-0000-0000-000000000002
uuid3=AAAAAAAA-0000-0000-0000-000000000003
uuid4=AAAAAAAA-0000-0000-0000-000000000004
members=("$uuid1" "$uuid2" "$uuid3" "$uuid4")

inventory() {
    local first_size=$1 index uuid
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<plist version="1.0"><dict><key>AllDisksAndPartitions</key><array>'
    index=10
    for uuid in "${members[@]}"; do
        printf '<dict><key>DeviceIdentifier</key><string>disk%d</string>\n' "$index"
        printf '<key>Content</key><string>GUID_partition_scheme</string><key>Partitions</key><array><dict>\n'
        printf '<key>DiskUUID</key><string>%s</string><key>Content</key><string>ZFS</string>\n' "$uuid"
        printf '<key>Size</key><integer>%s</integer></dict></array></dict>\n' "$first_size"
        first_size=134217728
        index=$((index + 1))
    done
    printf '</array></dict></plist>\n'
}
inventory 67108864 > "$TERRACLI_TEST_INVENTORY"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
match() { /usr/bin/grep -Fq -- "$1" "$2" || fail "Expected '$1' in $2"; }
missing() { [[ ! -e "$1" && ! -L "$1" ]] || fail "Unexpected path $1"; }
out="$fixture/stdout"
err="$fixture/stderr"
rejected() {
    local code=$1
    shift
    local status=0
    "$@" > "$out" 2> "$err" || status=$?
    [[ "$status" == "$code" ]] || fail "Expected exit $code, got $status for $*. $(cat "$err")"
}

"$fixture/production" --help > "$out"
match 'zfs-fskit register' "$out"
match 'zfs-fskit register-config' "$out"
match 'zfs-fskit mount-instructions' "$out"
zpool --help > "$out"
match 'zpool scrub POOL' "$out"
zfs-fskit zpool list > "$out"
match 'Keine eingehängten oder registrierten' "$out"
missing "$base"
rejected 2 zpool create testpool
rejected 2 zfs snapshot testpool/child@snap
rejected 2 zpool status ../../escape
rejected 1 zpool status testpool
match 'nicht registriert' "$err"
rejected 1 zfs-fskit mount-instructions testpool
match 'nicht registriert' "$err"
missing "$TERRACLI_TEST_LOG"

zfs-fskit-files put testpool 'local source' 'literal $(touch unsafe)' '' > "$out"
match "[$cli_tools/zfs-fskit-files]" "$out"
match '<local source>' "$out"
match '<literal $(touch unsafe)>' "$out"
match '<>' "$out"
zfs-fskit files ls testpool > "$out"
match "[$cli_tools/zfs-fskit-files]" "$out"
zfs-fskit-pool '--literal arg' > "$out"
match "[$pool_tools/zfs-fskit-pool]" "$out"
match '<--literal arg>' "$out"
zfs-fskit-disks '--literal arg' > "$out"
match '<--literal arg>' "$out"
zfs-fskit-host mount 'zfs://localhost/testpool' ro > "$out"
match "[$app/Contents/MacOS/ZFSFSKitActivator]" "$out"
match '<zfs://localhost/testpool>' "$out"
match '<ro>' "$out"

mkdir -p "$TERRACLI_TEST_HOME/Applications"
ln -s "$app" "$TERRACLI_TEST_HOME/Applications/ZFSFSKit.app"
cp "$cli" "$fixture/standalone"
"$fixture/standalone" files ls testpool > "$out"
match "[$cli_tools/zfs-fskit-files]" "$out"

rejected 1 zfs-fskit register testpool "$uuid1" "$uuid1" "$uuid3" "$uuid4"
match 'Vier verschiedene GPT-Partitions-UUIDs' "$err"
missing "$base"
TERRACLI_TEST_MODE=malformed rejected 1 zfs-fskit register testpool "${members[@]}"
match 'gültige Pool-Identität' "$err"
missing "$base"
TERRACLI_TEST_MODE=failed rejected 7 zfs-fskit register testpool "${members[@]}"
missing "$base"
: > "$TERRACLI_TEST_LOG"
zfs-fskit register testpool aaaaaaaa-0000-0000-0000-000000000001 "$uuid2" "$uuid3" "$uuid4" > "$out"
match 'wurde lokal registriert' "$out"
[[ "$(/usr/bin/stat -f '%Lp' "$base" "$base/testpool" "$config")" == $'700\n700\n600' ]] || fail 'Private registration permissions'
match "$TERRACLI_TEST_GUID" "$config"
match "$uuid1" "$config"
match '67108864' "$config"
match '134217728' "$config"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == status ]] || fail 'Registration must be read-only'
zfs-fskit mount-instructions testpool > "$out"
match "'$TERRACLI_TEST_BROKER' 'serve' 'testpool' '$uuid1' '$uuid2' '$uuid3' '$uuid4'" "$out"
match "'$app/Contents/MacOS/ZFSFSKitActivator' 'mount' 'zfs://localhost/testpool'" "$out"
match 'Serving zfs://localhost/testpool' "$out"
match 'Ctrl-C' "$out"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == status ]] || fail 'Mount instructions must not run the broker'

rejected 1 zfs-fskit register testpool "${members[@]}"
match 'bereits registriert' "$err"
zpool status testpool > "$out"
match "testpool guid=$TERRACLI_TEST_GUID RAIDZ1" "$out"
match 'read=0 write=0 checksum=0' "$out"
TERRACLI_TEST_HEALTH=DEGRADED zpool list > "$out"
match $'testpool\t'"$TERRACLI_TEST_GUID"$'\tDEGRADED' "$out"
zfs list testpool > "$out"
match $'testpool\t513\t1024\t-' "$out"

: > "$TERRACLI_TEST_LOG"
TERRACLI_TEST_GUID=3 rejected 1 zpool scrub testpool
match 'GUID stimmt nicht' "$err"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == status ]] || fail 'Wrong GUID must prevent scrub'
: > "$TERRACLI_TEST_LOG"
inventory 67112960 > "$TERRACLI_TEST_INVENTORY"
rejected 1 zfs snapshot testpool@nightly
match 'GPT-Partitionsgrößen stimmen nicht' "$err"
[[ ! -s "$TERRACLI_TEST_LOG" ]] || fail 'Wrong sizes must prevent all broker operations'
inventory 67108864 > "$TERRACLI_TEST_INVENTORY"
zpool scrub testpool > "$out"
match 'Scrub für testpool abgeschlossen' "$out"
zfs snapshot 'testpool@nightly 12:00' > "$out"
match 'Snapshot testpool@nightly 12:00 erstellt' "$out"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == $'status\nscrub\nstatus\nsnapshot' ]] || fail 'Writes require a preceding status'
match $'snapshot\ttestpool\t'"$uuid1"$'\t'"$uuid2"$'\t'"$uuid3"$'\t'"$uuid4"$'\tnightly 12:00' "$TERRACLI_TEST_LOG"

: > "$TERRACLI_TEST_LOG"
export TERRACLI_TEST_MOUNTS='[{"source":"zfs://localhost/testpool","type":"zfs","path":"/Volumes/FSKit test","flags":0,"extendedFlags":2,"blockSize":4096,"blocks":200,"freeBlocks":60,"availableBlocks":50},{"source":"otherpool","type":"zfs","path":"/Volumes/Other","flags":0,"extendedFlags":2,"blockSize":4096,"blocks":18446744073709551615,"freeBlocks":60,"availableBlocks":50},{"source":"zfs://localhost/fakepool","type":"zfs","path":"/Volumes/Fake","flags":0,"extendedFlags":0},{"source":"zfs://localhost/rootpool","type":"zfs","path":"/","flags":16384,"extendedFlags":2}]'
zpool status testpool > "$out"
match '/Volumes/FSKit test' "$out"
match 'Gesundheit wurde nicht geprüft' "$out"
zpool list > "$out"
match $'testpool\t-\tNICHT GEPRÜFT' "$out"
match $'otherpool\t-\tNICHT GEPRÜFT' "$out"
if grep -Eq 'ONLINE|fakepool|rootpool' "$out"; then fail 'Invalid or fabricated active health'; fi
zfs list testpool > "$out"
match $'testpool\t573440\t204800\t/Volumes/FSKit test' "$out"
zfs list otherpool > "$out"
match $'otherpool\t-\t-\t/Volumes/Other' "$out"
rejected 1 zpool scrub testpool
match 'ist über FSKit eingehängt' "$err"
rejected 1 zfs snapshot testpool@blocked
rejected 1 zfs-fskit register otherpool "${members[@]}"
[[ ! -s "$TERRACLI_TEST_LOG" ]] || fail 'Active mounts must not call broker'
export TERRACLI_TEST_MOUNTS='[]'

mv "$config" "$fixture/original.json"
ln -s "$fixture/original.json" "$config"
rejected 1 zpool status testpool
rejected 1 zfs-fskit register testpool "${members[@]}"
[[ ! -s "$TERRACLI_TEST_LOG" ]] || fail 'Config symlink must prevent broker calls'
rm "$config"
mv "$fixture/original.json" "$config"
chmod 644 "$config"
rejected 1 zpool status testpool
match 'Unsichere Eigentumsrechte' "$err"
chmod 600 "$config"
/bin/chmod +a 'everyone allow write' "$config"
rejected 1 zpool status testpool
match 'erweiterte ACL' "$err"
/bin/chmod -N "$config"
ln "$config" "$fixture/hard-link.json"
rejected 1 zpool status testpool
match 'Unsichere Eigentumsrechte' "$err"
rm "$fixture/hard-link.json"

mv "$base/testpool" "$fixture/real-testpool"
ln -s "$fixture/real-testpool" "$base/testpool"
rejected 1 zpool status testpool
rejected 1 zfs-fskit register testpool "${members[@]}"
rm "$base/testpool"
mv "$fixture/real-testpool" "$base/testpool"
mv "$base" "$fixture/real-base"
ln -s "$fixture/real-base" "$base"
rejected 1 zfs-fskit register unexpected "${members[@]}"
missing "$fixture/real-base/unexpected"
rm "$base"
mv "$fixture/real-base" "$base"
[[ ! -s "$TERRACLI_TEST_LOG" ]] || fail 'Unsafe paths must prevent broker calls'

zfs-fskit register racing "${members[@]}" > "$fixture/race1.out" 2> "$fixture/race1.err" &
first=$!
zfs-fskit register racing "${members[@]}" > "$fixture/race2.out" 2> "$fixture/race2.err" &
second=$!
first_status=0
second_status=0
wait "$first" || first_status=$?
wait "$second" || second_status=$?
[[ $((first_status + second_status)) == 1 ]] || fail 'Concurrent registration must have exactly one winner'
zpool status racing > "$out"
match "racing guid=$TERRACLI_TEST_GUID RAIDZ1" "$out"
[[ -z "$(find "$base/racing" -name '.pool-*' -print)" ]] || fail 'Concurrent registration must clean temporary files'

: > "$TERRACLI_TEST_LOG"
mkdir "$fixture/Private transfer"
input="$fixture/Private transfer/pool.json"
/usr/bin/sed 's/"testpool"/"imported"/' "$config" > "$input"
chmod 644 "$input"
input_bytes=$(wc -c < "$input")
printf '%*s' "$((16384 - input_bytes))" '' >> "$input"
cp "$input" "$fixture/source-copy.json"
rejected 2 zfs-fskit register-config

ln -s "$input" "$fixture/symlink.json"
rejected 1 zfs-fskit register-config "$fixture/symlink.json"
ln -s "$fixture/Private transfer" "$fixture/symlink-directory"
rejected 1 zfs-fskit register-config "$fixture/symlink-directory/pool.json"
ln "$input" "$fixture/other-link.json"
rejected 1 zfs-fskit register-config "$input"
rm "$fixture/other-link.json"
mkfifo "$fixture/fifo"
rejected 1 zfs-fskit register-config "$fixture/fifo"
chmod 666 "$input"
rejected 1 zfs-fskit register-config "$input"
chmod 644 "$input"
/bin/chmod +a 'everyone allow write' "$input"
rejected 1 zfs-fskit register-config "$input"
/bin/chmod -N "$input"
printf ' ' >> "$input"
rejected 1 zfs-fskit register-config "$input"
match '16384 Byte' "$err"
cp "$fixture/source-copy.json" "$input"

/usr/bin/sed 's/"testpool"/"..\/invalid"/' "$config" > "$fixture/invalid.json"
rejected 1 zfs-fskit register-config "$fixture/invalid.json"
/usr/bin/sed "s/$uuid1/$uuid2/" "$config" > "$fixture/invalid.json"
rejected 1 zfs-fskit register-config "$fixture/invalid.json"
match 'Vier verschiedene GPT-Partitions-UUIDs' "$err"
/usr/bin/sed "s/\"$uuid4\"/\"$uuid4\", \"invalid\"/; s/\"testpool\"/\"imported\"/" "$config" > "$fixture/invalid.json"
rejected 1 zfs-fskit register-config "$fixture/invalid.json"
match 'Vier verschiedene GPT-Partitions-UUIDs' "$err"
/usr/bin/sed 's/67108864/67112960/; s/"testpool"/"imported"/' "$config" > "$fixture/invalid.json"
rejected 1 zfs-fskit register-config "$fixture/invalid.json"
match 'Partitionsgrößen stimmen nicht' "$err"
[[ ! -s "$TERRACLI_TEST_LOG" ]] || fail 'Unsafe or unmatched inputs must not call broker'

TERRACLI_TEST_GUID=3 rejected 1 zfs-fskit register-config "$input"
match 'GUID stimmt nicht' "$err"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == status ]] || fail 'GUID mismatch calls only read-only status'
missing "$base/imported"
: > "$TERRACLI_TEST_LOG"
zfs-fskit register-config "$input" > "$out"
match 'imported wurde lokal registriert' "$out"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == status ]] || fail 'Import must be read-only'
[[ "$(/usr/bin/stat -f '%Lp' "$base/imported" "$base/imported/pool.json")" == $'700\n600' ]] || fail 'Import must create private registration'
cmp "$input" "$fixture/source-copy.json"
cp "$base/imported/pool.json" "$fixture/registered-copy.json"
rejected 1 zfs-fskit register-config "$input"
match 'bereits registriert' "$err"
cmp "$base/imported/pool.json" "$fixture/registered-copy.json"
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == status ]] || fail 'An existing registration must prevent broker calls'

printf '{"pool":"inert","members":["%s","%s","%s","%s"],"sizes":[67108864,134217728,134217728,134217728],"guid":"%s","command":"touch marker","socket":"/untrusted"}\n' \
    "$uuid1" "$uuid2" "$uuid3" "$uuid4" "$TERRACLI_TEST_GUID" > "$fixture/extra-fields.json"
zfs-fskit register-config "$fixture/extra-fields.json" > "$out"
if /usr/bin/grep -Eq 'command|socket|untrusted' "$base/inert/pool.json"; then fail 'Foreign fields must not be stored'; fi
[[ "$(cut -f 1 "$TERRACLI_TEST_LOG")" == $'status\nstatus' ]] || fail 'Foreign fields must not be used by broker'

printf 'FSKit installer CLI synthetic tests passed.\n'
