#!/bin/bash
# Installs IrisXeCore.kext into the OpenCore EFI (EFI/OC/Kexts), where OpenCore injects it at boot.
# Looks at every EFI partition and uses the one that already has EFI/OC/Kexts/IrisXeCore.kext; stops if it finds
# none or more than one. v0.70.4: the old kext is kept OUTSIDE the EFI, in ~/IrisXe-backup/IrisXeCore.kext.old (the EFI is
# small; a full EFI damaged IrisXeCore once), and the script checks there is room before copying.
# Restart afterwards. Run: bash install-core.sh
cd "$(dirname "$0")" || exit 1
K=IrisXeCore.kext
if [ ! -d "$K" ]; then echo "ERROR: $K is not in $(pwd)"; exit 1; fi
# v0.58.3: never put an incomplete kext into the EFI (on 21 Nov an empty IrisXeCore.kext ended up there and the GPU
# driver did not load)
if [ ! -f "$K/Contents/Info.plist" ] || [ ! -s "$K/Contents/MacOS/IrisXeCore" ]; then
    echo "ERROR: $K in $(pwd) is incomplete (no Contents/Info.plist or Contents/MacOS/IrisXeCore). Download the build again."
    exit 1
fi
V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$K/Contents/Info.plist" 2>/dev/null || echo "?")
found=()
for p in $(diskutil list | awk '/EFI/ {print $NF}'); do
    sudo diskutil mount "$p" >/dev/null 2>&1
    mp=$(diskutil info "$p" | awk -F': *' '/Mount Point/ {print $2}')
    [ -n "$mp" ] && [ -d "$mp/EFI/OC/Kexts/$K" ] && found+=("$mp")
done
if [ "${#found[@]}" -ne 1 ]; then
    echo "ERROR: expected exactly one EFI partition with EFI/OC/Kexts/$K, found ${#found[@]}: ${found[*]}"
    echo "Nothing was changed."
    exit 1
fi
D="${found[0]}/EFI/OC/Kexts"
OLD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$D/$K/Contents/Info.plist" 2>/dev/null || echo "?")
echo "== $K in $D: installed $OLD -> new $V"
B="$HOME/IrisXe-backup"
mkdir -p "$B" || exit 1
sudo rm -rf "$D/$K.old"                                   # older builds left the backup in the EFI
NEED=$(du -sk "$K" | awk '{print $1}')
FREE=$(df -k "${found[0]}" | awk 'NR==2 {print $4}')
HAVE=$(du -sk "$D/$K" | awk '{print $1}')
if [ -n "$FREE" ] && [ $((FREE + HAVE)) -lt $((NEED + 512)) ]; then
    echo "ERROR: not enough free space in the EFI (${FREE} KB free, need about ${NEED} KB). Nothing was changed."
    df -h "${found[0]}"
    exit 1
fi
sudo rm -rf "$B/$K.old"
sudo cp -R "$D/$K" "$B/$K.old" || { echo "ERROR: could not back up the old kext to $B. Nothing was changed."; exit 1; }
sudo rm -rf "$D/$K"
sudo cp -R "$K" "$D/" || { echo "copy failed, putting the old one back"; sudo rm -rf "$D/$K"; sudo cp -R "$B/$K.old" "$D/$K"; exit 1; }
sudo xattr -cr "$D/$K"
if ! cmp -s "$K/Contents/MacOS/IrisXeCore" "$D/$K/Contents/MacOS/IrisXeCore" || ! cmp -s "$K/Contents/Info.plist" "$D/$K/Contents/Info.plist"; then
    echo "ERROR: the copy in the EFI is not the same as the new kext (EFI full?). Putting the old one back."
    df -h "${found[0]}"
    sudo rm -rf "$D/$K"; sudo cp -R "$B/$K.old" "$D/$K"
    exit 1
fi
echo "== done: $K $V is in the EFI (old one kept in $B/$K.old). Restart the Mac to load it."
