#!/bin/zsh
# Builds build/Umbrafold.app for this Mac, to try it out. For something to share, use release.sh.
#
# Signed ad hoc by default, so macOS asks for permissions again after each rebuild. release.sh sets:
#   SIGN_ID    the certificate to sign with
#   UNIVERSAL  set to 1 to build for Apple silicon and Intel
set -euo pipefail
cd "${0:A:h}/.."

APP=build/Umbrafold.app
ICONSET=build/AppIcon.iconset
IDENTIFIER="$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)"

flags=(-c "${CONFIGURATION:-release}")
[[ "${UNIVERSAL:-0}" == 1 ]] && flags+=(--arch arm64 --arch x86_64)
swift build "${flags[@]}" --product Umbrafold
swift build "${flags[@]}" --product umbrafold-worker
BIN="$(swift build "${flags[@]}" --show-bin-path)"

# The app must not contain networking code.
for program in Umbrafold umbrafold-worker; do
    if nm -u "$BIN/$program" | grep -E "URLSession|_nw_|CFSocket|CFHTTP|getaddrinfo|_connect$|_socket$"; then
        echo "Networking code found in $program." >&2
        exit 1
    fi
done

rm -rf "$APP" "$ICONSET"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchAgents"
cp "$BIN/Umbrafold" "$BIN/umbrafold-worker" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/LoginItem.plist "$APP/Contents/Library/LaunchAgents/$IDENTIFIER.plist"
cp LICENSE "$APP/Contents/Resources/LICENSE"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

sign=(codesign --force --options runtime --sign "${SIGN_ID:--}")
[[ -n "${SIGN_ID:-}" ]] && sign+=(--timestamp)
"${sign[@]}" --identifier "$IDENTIFIER.worker" "$APP/Contents/MacOS/umbrafold-worker"
"${sign[@]}" "$APP"
codesign --verify --strict --deep "$APP"
echo "Built $PWD/$APP"
