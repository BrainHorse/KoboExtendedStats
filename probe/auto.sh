#!/bin/sh
# One worker per boot. Never keep a script, descriptor or cwd on USB storage.
set -eu
umask 077
base=/mnt/onboard/.adds/readstats
state=/tmp/readstats-auto
mounts=/proc/self/mountinfo
mount_id() {
    awk '$5=="/mnt/onboard" && $6 ~ /^rw(,|$)/ {print $1; exit}' "$mounts"
}
running() {
    [ -s "$state/pid" ] || return 1
    pid=$(cat "$state/pid")
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$pid" 2>/dev/null || return 1
    tr '\000' '\n' < "/proc/$pid/cmdline" | grep -qxF "$state/worker.sh"
}
show() {
    if running; then
        if [ -f "$state/stop" ]; then echo "Auto: stopping"
        elif [ -s "$state/status" ]; then cat "$state/status"
        else echo "Auto: starting"; fi
    else
        echo "Auto: off"
        if [ -f "$state/failure" ]; then cat "$state/failure"; fi
    fi
}
case "$1" in
    status) show; exit 0 ;;
    disable)
        if running; then
            : > "$state/stop"
            echo "Stopping. Allow up to 60 seconds."
        else show; fi
        exit 0 ;;
    enable)
        cd /tmp
        if running; then
            qndb -m mwcToast 2500 "ReadStats already enabled" || :
            exit 0
        fi
        # mkdir also arbitrates two simultaneous launches.
        if ! mkdir "$state" 2>/dev/null; then
            [ -s "$state/pid" ] && ! running || exit 1
            if kill -0 "$pid" 2>/dev/null; then exit 1; fi
            mkdir "$state/retiring" 2>/dev/null || exit 1
            if [ "$(cat "$state/pid")" != "$pid" ]; then rmdir "$state/retiring"; exit 1; fi
            mv "$state" "$state.old.$$" || exit 1
            mkdir "$state" || exit 1
        fi
        cp "$base/auto.sh" "$state/worker.sh"
        exec /bin/sh "$state/worker.sh" worker </dev/null >/dev/null 2>&1 ;;
    worker) [ "$0" = "$state/worker.sh" ] || exit 2 ;;
    *) exit 2 ;;
esac
cd "$state"
echo "$$" > pid
pages=0
seq=0
volume=
journal=
status() {
    printf 'Auto: %s\nPage signals: %s\n' "$1" "$pages" > next
    mv next status
}
toast() { qndb -m mwcToast 3000 "$1" >/dev/null 2>&1 || :; }
failed() {
    echo "$1" > failure
    toast "ReadStats stopped: $1"
    exit 1
}
# The mount ID changes when Nickel re-exports and remounts user storage.
# Each append opens the existing private journal for just one line.
append() {
    [ -n "$volume" ] && [ "$(mount_id)" = "$volume" ] || return 1
    [ -f "$journal" ] && [ ! -L "$journal" ] || failed "Journal missing"
    printf '%s\t%s\t%s\t%s\n' "$seq" "$(date +%s)" "$1" "$2" >> "$journal" ||
        failed "Write failed"
    seq=$((seq+1))
}
open_segment() {
    [ -d "$base" ] && [ ! -L "$base" ] || failed "Storage unavailable"
    journal="$base/auto-$(date +%s)-$$-$segment.tsv"
    segment=$((segment+1))
    seq=0
    (set -C; : > "$journal") || failed "Cannot create journal"
    append begin 0
}
connect() {
    if answer=$(qndb -t 3000 -m ndbCurrentView 2>&1); then
        case "$answer" in ""|*failed*|*Error*|*"interface not valid"*) return 1 ;; esac
        return 0
    fi
    return 1
}
segment=0
connected=no
while [ ! -e stop ]; do
    current=$(mount_id)
    if [ -z "$current" ]; then
        volume=
        connected=no
        status "paused for USB"
        sleep 5
        continue
    fi
    if [ "$current" != "$volume" ]; then
        volume=$current
        connected=no
        open_segment || { volume=; continue; }
    fi
    if [ "$connected" = no ]; then
        if ! connect; then
            status "NickelDBus unavailable"
            sleep 15
            continue
        fi
        append ready 0 || continue
        connected=yes
        status "listening"
        toast "ReadStats Auto ready"
    fi
    # qndb exits after a single signal. A timeout is a health check, not EOF.
    before=$(date +%s)
    rc=0
    response=$(qndb -t 60000 -s rvPageChanged 2>&1) || rc=$?
    [ ! -e stop ] || break
    [ "$(mount_id)" = "$volume" ] || continue
    case "$response" in *"timeout expired"*) if connect; then continue; fi; rc=1 ;; esac
    if [ "$rc" -ne 0 ] || [ -z "$response" ]; then
        if [ $(( $(date +%s) - before )) -ge 55 ] && connect; then continue; fi
        append gap 0 || continue
        connected=no
        status "listener interrupted"
        sleep 5
        continue
    fi
    page=${response#rvPageChanged }
    case "${page#-}" in
        ''|*[!0-9]*)
            append gap 0 || continue
            failed "Unexpected page data" ;;
    esac
    if ! [ "$page" -ge -2147483648 ] 2>/dev/null || ! [ "$page" -le 2147483647 ] 2>/dev/null; then
        append gap 0 || continue
        failed "Page out of range"
    fi
    append page "$page" || continue
    pages=$((pages+1))
    status "listening"
done
if [ -n "$journal" ]; then append end 0 || :; fi
status off
