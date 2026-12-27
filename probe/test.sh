#!/bin/sh
# Host smoke test with a mock qndb and disposable storage.
set -eu
cd "$(dirname "$0")"
cargo build --offline --locked
tmp=$(mktemp -d)
mkdir "$tmp/device"
cp target/debug/readstats-probe "$tmp/device/"
sed -e "s|^base=.*|base=$tmp/device|" -e "s|^dir=.*|dir=$tmp/state|" trial.sh > "$tmp/device/trial.sh"
cat > "$tmp/qndb" <<'MOCK'
#!/bin/sh
if [ "$2" = 3000 ]; then shift 2; fi
case "$2" in
    ndbVersion) echo fixture ;;
    ndbCurrentView) echo ReadingView ;;
    mwcToast) : ;;
    45000)
        n=$(wc -l <pages)
        if [ "$n" -lt 10 ]; then echo rvPageChanged $((41+n))
        elif [ "$n" -lt 12 ]; then echo rvPageChanged $((59-n))
        else exit 1
        fi ;;
    *) exit 2 ;;
esac
MOCK
chmod +x "$tmp/qndb"
PATH="$tmp:$PATH" sh "$tmp/device/trial.sh" start
sh "$tmp/device/trial.sh" save
grep -q 'End: 12 page signals' "$tmp/device/"*.log
grep -q 'Signal 12: page 48 (delta -1)' "$tmp/device/"*.log
cat > "$tmp/dbus-send" <<'MOCK'
#!/bin/sh
echo "   boolean $OWNER"
MOCK
chmod +x "$tmp/dbus-send"
export PATH="$tmp:$PATH"
OWNER=true sh "$tmp/device/trial.sh" check | grep -q 'NickelDBus: registered'
export OWNER=false
sh "$tmp/device/trial.sh" check | grep -q 'NickelDBus: offline'
cat > "$tmp/qndb" <<'MOCK'
#!/bin/sh
echo "org.freedesktop.DBus.Error.ServiceUnknown" >&2
exit 1
MOCK
if sh "$tmp/device/trial.sh" start; then exit 1; fi
output=$(sh "$tmp/device/trial.sh" save)
echo "$output"
echo "$output" | grep -q 'NickelDBus offline'
grep -q 'ndbVersion failed: org.freedesktop.DBus.Error.ServiceUnknown' "$tmp/device/"*.log
grep -q 'NickelDBus: offline' "$tmp/device/"check-*.log
grep -q 'Plugin file:' "$tmp/device/"check-*.log
# A backup mapping and its startup error must never count as a working module.
mkdir "$tmp/plugins"
echo fixture > "$tmp/plugins/libndb.so.failsafe"
sed "s|/usr/local/Kobo/imageformats|$tmp/plugins|g; s|/usr/local/Kobo/plugins/imageformats|$tmp/plugins2|g; s|/proc/|$tmp/proc/|g" "$tmp/device/trial.sh" > "$tmp/check.sh"
mkdir -p "$tmp/proc/42"
echo '/usr/local/Kobo/imageformats/libndb.so.failsafe' > "$tmp/proc/42/maps"
printf '#!/bin/sh\necho 42\n' > "$tmp/pidof"
cat > "$tmp/logread" <<'MOCK'
#!/bin/sh
echo 'nickel: (NickelDBus) (NickelHook) creating failsafe'
echo 'nickel: (NickelDBus) (NickelHook) ... failsafe: error: lib was loaded from the failsafe for some reason'
echo 'nickel: (NickelMenu) ... libndb.so error: permission denied'
MOCK
chmod +x "$tmp/pidof" "$tmp/logread"
sh "$tmp/check.sh" check | grep -q 'library: failsafe'
grep -q 'Module: failsafe' "$tmp/device/"check-*.log
grep -q 'Error hint: failsafe' "$tmp/device/"check-*.log

cat > "$tmp/logread" <<'MOCK'
#!/bin/sh
echo 'nickel: (NickelDBus) connecting 2networkFailedToConnect() to 2wmNetworkFailedToConnect()'
MOCK
sh "$tmp/check.sh" check >/dev/null
grep -q 'Error hint: none' "$tmp/device/"check-*.log

# Export only to a new directory. No files in the system tree may change.
sed "s|/mnt/onboard/.adds/readstats|$tmp/device|g; s|/usr/local/Kobo|$tmp/system|g; s|/usr/bin/qndb|$tmp/qndb|g; s|/mnt/onboard/.adds/nickeldbus|$tmp/version|g" backup.sh > "$tmp/backup.sh"
mkdir -p "$tmp/system/imageformats"
if sh "$tmp/backup.sh"; then exit 1; fi
printf 'fixture\n' > "$tmp/system/imageformats/libndb.so.failsafe"
sh "$tmp/backup.sh"
cmp "$tmp/system/imageformats/libndb.so.failsafe" "$tmp/device/"backup-*/main-libndb.so.failsafe.bin
test ! -e "$tmp/system/imageformats/libndb.so"
grep -q 'Verified libraries: 1' "$tmp/device/"backup-*/COMPLETE
sh "$tmp/backup.sh"
test "$(find "$tmp/device" -name COMPLETE | wc -l)" -eq 2

# Exercise the manual rename only in a disposable system tree.
sed "s|/mnt/onboard/.adds/readstats|$tmp/device|g; s|/usr/local/Kobo|$tmp/system|g; s|/mnt/onboard/.adds/nickeldbus|$tmp/version|g" restore.sh > "$tmp/restore.sh"
active=$tmp/system/imageformats/libndb.so
backup=$(find "$tmp/device" -name COMPLETE | head -1)
id=${backup%/COMPLETE}
id=${id##*/backup-}
digest=$(sha256sum "$active.failsafe" | cut -d' ' -f1)
restore() { sh "$tmp/restore.sh" "$id" "$digest"; }
reject() { if restore; then exit 1; fi; test -f "$active.failsafe"; }
reject
echo 0.2.0 > "$tmp/version"
echo existing > "$active"
reject
grep -qx existing "$active"
mv "$active" "$tmp/existing"
ln -s "$tmp/missing" "$active"
reject
mv "$active" "$tmp/link"
echo changed > "$active.failsafe"
reject
echo fixture > "$active.failsafe"
mv "$backup" "$tmp/incomplete"
reject
mv "$tmp/incomplete" "$backup"
restore
test ! -e "$active.failsafe"
cmp "$active" "${backup%/COMPLETE}/main-libndb.so.failsafe.bin"
mv "$active" "$active.failsafe"
reject
test ! -e "$active"

# A parser failure is distinct from an idle reader.
mkdir "$tmp/state"
cp "$tmp/device/readstats-probe" "$tmp/state/probe"
: > "$tmp/state/status"
printf 'unexpected output\n' > "$tmp/state/pages"
output=$(sh "$tmp/device/trial.sh" save)
echo "$output" | grep -q 'Unrecognized output. Count unreliable.'

# A dead service must fail before spawning the listener, even with no Wi-Fi.
OWNER=true sh "$tmp/device/trial.sh" preflight
for owner in false unknown; do
    if OWNER=$owner sh "$tmp/check.sh" preflight; then exit 1; fi
    warning=$(OWNER=$owner sh "$tmp/check.sh" blocked)
    echo "$warning" | grep -q 'ReadStats did not start'
    echo "$warning" | grep -q 'NickelDBus in failsafe'
    test ! -e "$tmp/state"
done
mkdir "$tmp/state"
if OWNER=true sh "$tmp/device/trial.sh" preflight; then exit 1; fi
OWNER=true sh "$tmp/device/trial.sh" blocked | grep -q 'Save the previous trial'
cp "$tmp/device/readstats-probe" "$tmp/state/probe"
echo 'NickelDBus: registered' > "$tmp/state/status"
echo 'rvPageChanged 2' > "$tmp/state/pages"
OWNER=false sh "$tmp/device/trial.sh" save | grep -q 'Capture may be incomplete'
