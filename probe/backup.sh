#!/bin/sh
# Export the installed NickelDBus files without modifying the system partition.
set -eu
umask 077
base=/mnt/onboard/.adds/readstats
out="$base/backup-$(date +%s)-$$"
mkdir "$out"
cd "$out"
found=0
copy_file() {
    src=$1
    dest=$2
    [ -s "$src" ] && [ -f "$src" ] || return 0
    cp "$src" "$dest"
    if command -v cmp >/dev/null; then
        cmp "$src" "$dest" || exit 1
    elif command -v sha256sum >/dev/null; then
        before=$(sha256sum "$src")
        after=$(sha256sum "$dest")
        [ "${before%% *}" = "${after%% *}" ] || exit 1
    else
        echo "No comparison tool. Copy not verified."
        exit 1
    fi
    printf '%s\t%s\n' "$dest" "$src" >> paths.tsv
    if command -v sha256sum >/dev/null; then
        sha256sum "$dest" >> SHA256SUMS
    fi
}
for folder in /usr/local/Kobo/imageformats /usr/local/Kobo/plugins/imageformats; do
    case "$folder" in */plugins/imageformats) tag=plugins ;; *) tag=main ;; esac
    for name in libndb.so.failsafe libndb.so; do
        if [ -f "$folder/$name" ] && [ -s "$folder/$name" ]; then
            copy_file "$folder/$name" "$tag-$name.bin"
            found=$((found+1))
        fi
    done
done
if [ "$found" -eq 0 ]; then
    echo "No NickelDBus library found. Backup incomplete."
    exit 1
fi
copy_file /usr/bin/qndb qndb.bin
copy_file /mnt/onboard/.adds/nickeldbus version.txt
printf 'Verified libraries: %s\n' "$found" > COMPLETE
echo "NickelDBus backup verified."
echo "Connect USB to copy it to the Mac."
