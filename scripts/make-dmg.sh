#!/bin/zsh
# Packs build/Umbrafold.app into the installer window: scripts/make-dmg.sh output.dmg
set -euo pipefail
cd "${0:A:h}/.."

OUTPUT="${1:?Usage: make-dmg.sh output.dmg}"
APP=build/Umbrafold.app
WORK="$(mktemp -d)"
VOLUME=/Volumes/Umbrafold
trap '[[ -n "${mounted:-}" ]] && hdiutil detach -quiet -force "$VOLUME"; rm -rf "$WORK"' EXIT

if [[ -e "$VOLUME" ]]; then
    echo "Eject the Umbrafold disk first." >&2
    exit 1
fi

mkdir -p "$WORK/disk/.background"
ditto "$APP" "$WORK/disk/Umbrafold.app"
ln -s /Applications "$WORK/disk/Applications"
cp "$APP/Contents/Resources/AppIcon.icns" "$WORK/disk/.VolumeIcon.icns"
swift scripts/make-dmg-background.swift "$WORK/background.png" "$WORK/background@2x.png"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" \
    -out "$WORK/disk/.background/background.tiff" 2>/dev/null

hdiutil create -quiet -volname Umbrafold -srcfolder "$WORK/disk" -fs HFS+ -format UDRW "$WORK/draft.dmg"
hdiutil attach -quiet -nobrowse -noautoopen "$WORK/draft.dmg"
mounted=1
swift scripts/make-dmg-layout.swift "$VOLUME"
# Tells Finder that the disk has its own icon.
xattr -wx com.apple.FinderInfo "$(printf '0000000000000000 0400 %044d' 0 | tr -d ' ')" "$VOLUME"
hdiutil detach -quiet "$VOLUME"
mounted=

rm -f "$OUTPUT"
hdiutil convert -quiet "$WORK/draft.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUTPUT"
echo "Packed $OUTPUT"
