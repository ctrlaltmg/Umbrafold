#!/bin/zsh
# Makes build/Umbrafold-<version>.dmg, signed and notarized by Apple so it opens without a security alert.
#
# Needs a "Developer ID Application" certificate in the keychain, and notarization credentials saved once with:
#   xcrun notarytool store-credentials Umbrafold
# Set NOTARY_PROFILE to use credentials saved under another name.
set -euo pipefail
cd "${0:A:h}/.."

NOTARY_PROFILE="${NOTARY_PROFILE:-Umbrafold}"
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
APP=build/Umbrafold.app
DMG="build/Umbrafold-$VERSION.dmg"

fail() { echo "$1" >&2; exit 1; }

# Check everything that could stop the release before starting.
# The certificate is picked by fingerprint, since names with accents don't survive every locale.
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ { print $2; exit }')}"
[[ -n "$SIGN_ID" ]] || fail "No Developer ID Application certificate found in the keychain."
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 ||
    fail "Apple notarization isn't set up. Run: xcrun notarytool store-credentials $NOTARY_PROFILE"

notarize() {
    local result id
    result="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
    if [[ "$(plutil -extract status raw - <<<"$result")" != Accepted ]]; then
        id="$(plutil -extract id raw - <<<"$result")"
        xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2
        fail "Apple didn't accept $1."
    fi
}

swift test

# The app gets its own ticket, so it also opens on a Mac that is offline.
SIGN_ID="$SIGN_ID" UNIVERSAL=1 ./scripts/build.sh
ditto -c -k --keepParent "$APP" build/notarize.zip
notarize build/notarize.zip
rm build/notarize.zip
xcrun stapler staple "$APP"

./scripts/make-dmg.sh "$DMG"
codesign --sign "$SIGN_ID" --timestamp "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

# The same checks macOS makes after a download.
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
spctl --assess --type execute --verbose "$APP"
shasum -a 256 "$DMG"
echo "Ready to share: $PWD/$DMG"
