#!/bin/sh
# A short one-shot experiment. Keep the mounted volume idle while waiting.
set -eu
umask 077
base=/mnt/onboard/.adds/readstats
dir=/tmp/readstats-trial
# Ask the bus daemon directly. A synchronous NickelMenu command must
# not wait for a reply from Nickel's own UI thread.
service_status() {
    reply=$(dbus-send --system --print-reply --reply-timeout=1500 \
        --dest=org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus.NameHasOwner string:com.github.shermp.nickeldbus 2>&1) || reply=
    case "$reply" in
        *"boolean true"*) echo "NickelDBus: registered" ;;
        *"boolean false"*) echo "NickelDBus: offline" ;;
        *) echo "NickelDBus: unknown" ;;
    esac
    if command -v qndb >/dev/null; then echo "qndb: found"; else echo "qndb: missing"; fi
    for pid in $(pidof nickel 2>/dev/null || :); do
        if [ -r "/proc/$pid/maps" ]; then
            if grep -qiE '/lib(ndb|nickeldbus)[.]so[.]failsafe([[:space:]]|$)' "/proc/$pid/maps"; then
                echo "NickelDBus library: failsafe"
            elif grep -qiE '/lib(ndb|nickeldbus)[.]so([[:space:]]|$)' "/proc/$pid/maps"; then
                echo "NickelDBus library: loaded"
            else
                echo "NickelDBus library: not seen"
            fi
        fi
    done
}
check_report() {
    service_status
    echo "Architecture: $(uname -m)"
    found=no; backup=no
    for plugin in /usr/local/Kobo/imageformats/*.so* /usr/local/Kobo/plugins/imageformats/*.so*; do
        [ -f "$plugin" ] || continue
        echo "Plugin: ${plugin##*/}"
        case "${plugin##*/}" in
            libndb.so|libnickeldbus.so|libNickelDBus.so) found=yes ;;
            libndb.so.failsafe|libnickeldbus.so.failsafe|libNickelDBus.so.failsafe) backup=yes ;;
        esac
    done
    echo "Plugin file: $found"
    case "$found/$backup" in
        yes/yes) module=both ;;
        no/yes) module=failsafe ;;
        yes/no) module=normal ;;
        *) module=none ;;
    esac
    echo "Module: $module"
    log_state=unavailable; hint=none
    if entries=$(logread 2>/dev/null); then
        entries=$(printf '%s\n' "$entries" | grep -iE '\(NickelDBus\)|libndb[.]so|com[.]github[.]shermp[.]nickeldbus' | grep -v '(NickelMenu)' | tail -n 25)
        log_state=empty
        if [ -n "$entries" ]; then
            log_state=present
            echo "Recent NickelDBus log entries:"
            printf '%s\n' "$entries"
            hint=$(printf '%s\n' "$entries" | awk '
                { s=tolower($0) }
                s ~ /loaded from the failsafe|error creating failsafe/ {h="failsafe"; next}
                s ~ /accessdenied|permission denied|not allowed/ {h="denied"; next}
                s ~ /undefined symbol|cannot resolve/ {h="symbol"; next}
                s ~ /register/ && s ~ /fail|error/ {h="registration"; next}
                s ~ /cannot load|failed to load/ {h="load"; next}
                s ~ /(^|[^a-z])(error|failed)([^a-z]|$)/ && !h {h="other"}
                END { print h ? h : "none" }')
        fi
    fi
    echo "Log state: $log_state"
    echo "Error hint: $hint"
}
send_status() {
    [ -s "$base/wifi.url" ] || return 0
    auto_state=; auto_count=
    endpoint=$(cat "$base/wifi.url")
    # Only send enumerated values. Never send raw logs or book information.
    service=unknown; client=missing; library=unknown; plugin=unknown; signals=-; trace=
    module=none; log_state=unavailable; hint=none
    while IFS= read -r field; do
        case "$field" in
            "NickelDBus: registered") service=registered ;;
            "NickelDBus: offline") service=offline ;;
            "NickelDBus: unknown") service=unknown ;;
            "qndb: missing") client=missing ;;
            "qndb: found") client=found ;;
            "NickelDBus library: failsafe") library=failsafe ;;
            "Module: normal"|"Module: failsafe"|"Module: both"|"Module: none") module=${field#Module: } ;;
            "Log state: present"|"Log state: empty"|"Log state: unavailable") log_state=${field#Log state: } ;;
            "Error hint: failsafe"|"Error hint: denied"|"Error hint: symbol"|"Error hint: registration"|"Error hint: load"|"Error hint: other"|"Error hint: none") hint=${field#Error hint: } ;;
            "NickelDBus library: loaded") library=loaded ;;
            "NickelDBus library: not seen") library=unseen ;;
            "Plugin file: yes") plugin=yes ;;
            "Plugin file: no") plugin=no ;;
            "Auto: listening") auto_state=listening ;;
            "Auto: off") auto_state=off ;;
            "Auto: "*) auto_state=paused ;;
            "Page signals: "*)
                total=${field#Page signals: }
                case "$total" in *[!0-9]*|"") : ;; *) auto_count=$total ;; esac ;;
            "Trace: "*)
                steps=${field#Trace: }
                case "$steps" in
                    empty|overflow) trace=$steps ;;
                    *[!sfbFrBu]*|"") : ;;
                    *) if [ "${#steps}" -le 24 ]; then trace=$steps; fi ;;
                esac ;;
            "End: "*" page signals")
                count=${field#End: }; count=${count% page signals}
                case "$count" in *[!0-9]*|"") : ;; *) signals=$count ;; esac ;;
        esac
    done < "$report"
    url="$endpoint/$1/$service/$client/$library/$plugin/$signals"
    if [ "$1" = check ]; then url="$url/$module/$log_state/$hint"; fi
    if [ "$1" = trial ] && [ -n "$trace" ]; then url="$url/steps/$trace"; fi
    if [ "$1" = check ] && [ -n "$auto_state" ]; then
        url="$url/auto/$auto_state/${auto_count:--}"
    fi
    unset http_proxy HTTP_PROXY ALL_PROXY all_proxy
    if command -v curl >/dev/null; then
        ack=$(curl -q -fsS --max-time 3 "$url" 2>/dev/null) || ack=
    elif command -v wget >/dev/null; then
        ack=$(wget -q -T 3 -O - "$url" 2>/dev/null) || ack=
    else
        echo "Wi-Fi: no curl or wget"
        return 0
    fi
    if [ "$ack" = OK ]; then
        echo "Wi-Fi: received by Mac"
    else
        echo "Wi-Fi failed. Log saved on Kobo."
    fi
}
# Runs synchronously in NickelMenu. Never call Nickel's own methods here.
ready() {
    printf '%s\n' "$1" | grep -qx 'NickelDBus: registered' &&
        printf '%s\n' "$1" | grep -qx 'qndb: found'
}
case "$1" in
preflight)
    [ ! -e "$dir" ] && [ -s "$base/readstats-probe" ] && ready "$(service_status)" || exit 1
    ;;
blocked|check)
    report="$base/check-$(date +%s)-$$.log"
    (set -C; check_report > "$report")
    if [ "$1" = blocked ]; then
        echo "ReadStats did not start."
        if [ -e "$dir" ]; then echo "Save the previous trial first."; fi
        if [ ! -s "$base/readstats-probe" ]; then echo "Probe missing."; fi
    fi
    if ! ready "$(head -n 3 "$report")"; then
        echo "Capture unavailable."
        if grep -qx 'Module: failsafe' "$report"; then
            echo "NickelDBus in failsafe. Keep logs."
        fi
    fi
    head -n 3 "$report"
    if [ -f "$base/auto.sh" ]; then
        /bin/sh "$base/auto.sh" status | tee -a "$report"
    fi
    echo "Check saved on Kobo."
    send_status check
    ;;
start)
    cd /tmp
    if ! mkdir "$dir"; then
        qndb -m mwcToast 3000 "ReadStats: save the previous trial first"
        exit 1
    fi
    cp "$base/trial.sh" "$dir/run.sh"
    cp "$base/readstats-probe" "$dir/probe"
    chmod 700 "$dir/probe"
    exec /bin/sh "$dir/run.sh" record </dev/null >"$dir/status" 2>&1
    ;;
record)
    cd "$dir"
    : > pages
    echo "ReadStats trial"
    uname -m
    service_status
    for method in ndbVersion ndbCurrentView; do
        if answer=$(qndb -t 3000 -m "$method" 2>&1); then
            case "$answer" in
                *ServiceUnknown*|*"interface not valid"*|*"failed with"*) : ;;
                *) echo "$method: $answer"; continue ;;
            esac
        fi
        echo "$method failed: $answer"
        echo "$method" > failed
        exit 1
    done
    qndb -m mwcToast 2500 "ReadStats ready" || :
    n=0
    while [ "$n" -lt 24 ] && [ ! -f stop ]; do
        if result=$(qndb -t 45000 -s rvPageChanged 2>&1); then
            [ ! -f stop ] || break
            printf '%s\n' "$result" >> pages
            printf '%s %s\n' "$(date +%s)" "$result"
            n=$((n+1))
        else
            echo "Signal wait ended: $result"
            break
        fi
    done
    echo "Listener finished"
    ;;
save)
    if [ ! -d "$dir" ]; then echo "No trial. Start one in the reader."; exit 0; fi
    cd "$dir"
    : > stop
    current=$(service_status)
    if ! ready "$current"; then
        echo "Capture may be incomplete."
        echo "$current"
    fi
    report="$base/trial-$(date +%s)-$$.log"
    set -C
    {
        cat status
        echo "Status at Save"
        echo "$current"
        echo "---"
        if ! ./probe <pages; then
            echo "ARM probe failed. See raw results above."
        fi
    } > "$report" 2>&1
    if grep -q 'ServiceUnknown' "$report"; then
        echo "NickelDBus offline. Trial did not start."
        echo "Diagnostics saved."
    elif [ -f failed ]; then
        echo "Startup failed: $(cat failed)"
        echo "Diagnostics saved."
    elif grep -q '^Unparsed: ' "$report"; then
        echo "Unrecognized output. Count unreliable."
        grep '^End: ' "$report" || :
        echo "Diagnostics saved."
    elif grep -q '^End: 0 page signals$' "$report"; then
        echo "No page signals. Diagnostics saved."
    elif grep -q '^End: [0-9][0-9]* page signals$' "$report"; then
        echo "ReadStats saved"
        tail -n 4 "$report"
    else
        echo "Incomplete report. Check the log."
    fi
    send_status trial
    # Preserve the temporary run for troubleshooting until reboot.
    mv "$dir" "$dir-saved-$$"
    ;;
*) exit 2 ;;
esac
