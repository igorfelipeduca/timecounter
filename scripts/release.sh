#!/bin/zsh
# Builds TimeCounter, signs it with Developer ID, notarizes it and writes build/release/TimeCounter.dmg.
#
#   IDENTITY       codesign identity (default: "Developer ID Application")
#   KEYCHAIN       keychain that holds the identity, when it isn't in the default search list
#   ASC_KEY_ID     App Store Connect API key used by notarytool
#   ASC_ISSUER_ID
#   ASC_KEY_PATH   default: ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
set -euo pipefail
cd "${0:A:h}/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
IDENTITY="${IDENTITY:-Developer ID Application}"
ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
KC=(); [[ -n "${KEYCHAIN:-}" ]] && KC=(--keychain "$KEYCHAIN")
NOTARY=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait)
OUT=build/release
APP="$OUT/TimeCounter.app"
DMG="$OUT/TimeCounter.dmg"

notarize() {
    local log; log=$(xcrun notarytool submit "$1" "${NOTARY[@]}" | tee /dev/stderr)
    [[ "$log" == *"status: Accepted"* ]] || { echo "Notarization failed for $1" >&2; exit 1; }
}

rm -rf "$OUT" && mkdir -p "$OUT"
xcodebuild -project TimeCounter.xcodeproj -scheme TimeCounter -configuration Release \
    -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= -quiet build
ditto build/Build/Products/Release/TimeCounter.app "$APP"

# Inside out: the helper first, then the app that seals it.
for target in "$APP/Contents/Helpers/timecounter" "$APP"; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "${KC[@]}" "$target"
done
codesign --verify --strict --deep "$APP"

ditto -c -k --keepParent "$APP" "$OUT/TimeCounter.zip"
notarize "$OUT/TimeCounter.zip"
xcrun stapler staple "$APP"

mkdir "$OUT/dmg" && ditto "$APP" "$OUT/dmg/TimeCounter.app" && ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -volname TimeCounter -srcfolder "$OUT/dmg" -format UDZO -ov "$DMG"
codesign --timestamp --sign "$IDENTITY" "${KC[@]}" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

spctl --assess --type execute -v "$APP"
spctl --assess --type open --context context:primary-signature -v "$DMG"
echo "$DMG"
