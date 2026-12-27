#!/bin/sh
# Supervised, one-shot rename for an independently verified NickelDBus export.
set -eu
base=/mnt/onboard/.adds/readstats
system=/usr/local/Kobo
active=$system/imageformats/libndb.so
source_file=$active.failsafe
version=/mnt/onboard/.adds/nickeldbus
fail() { echo "Stopped. $1"; exit 1; }
regular() { [ -f "$1" ] && [ -s "$1" ] && [ ! -L "$1" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
verified() {
    regular "$1" || return 1
    sum=$(sha256sum "$1") || return 1
    [ "${sum%% *}" = "$expected" ]
}
[ "$#" = 2 ] || fail "Missing backup details."
case "$1" in ''|*[!0-9-]*) fail "Invalid backup ID." ;; esac
expected=$2
case "$expected" in *[!0-9a-f]*) fail "Invalid digest." ;; esac
[ "${#expected}" = 64 ] || fail "Invalid digest."
backup=$base/backup-$1
[ ! -L "$backup" ] && regular "$backup/COMPLETE" &&
    [ "$(cat "$backup/COMPLETE")" = "Verified libraries: 1" ] || fail "Check backup."
regular "$version" && [ "$(cat "$version")" = 0.2.0 ] || fail "Check version."
for file in "$active" "$system/plugins/imageformats/libndb.so" "$system/plugins/imageformats/libndb.so.failsafe"; do
    absent "$file" || fail "Another plugin exists."
done
verified "$backup/main-libndb.so.failsafe.bin" && verified "$source_file" ||
    fail "Library verification failed."
mkdir "$base/restore-attempted" 2>/dev/null || fail "Already attempted or storage unavailable."
sync || fail "Cannot save attempt."
absent "$active" && mv -i "$source_file" "$active" </dev/null &&
    absent "$source_file" && verified "$active" && sync ||
    fail "Inspect files before restarting."
echo "Library renamed. Power off, then on."
echo "Run ReadStats - Check."
