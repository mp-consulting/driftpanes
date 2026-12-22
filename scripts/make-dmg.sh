#!/bin/sh
# Packs "Driftpanes.app" into a drag-to-Applications disk image.
#   scripts/make-dmg.sh [app] [dmg]
#   defaults: ~/Library/Caches/Driftpane/dist/Driftpanes.app -> …/dist/Driftpanes.dmg
# Run scripts/bundle.sh first. The image is signed when SIGN_IDENTITY is set; notarization is
# a separate step (see .github/workflows/release.yml).
set -eu

CACHE="$HOME/Library/Caches/Driftpane"
APP="${1:-$CACHE/dist/Driftpanes.app}"
DMG="${2:-$CACHE/dist/Driftpanes.dmg}"
STAGE="$CACHE/dmg"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Driftpanes.app"
ln -s /Applications "$STAGE/Applications"

# hdiutil now and then fails with "Resource busy" on CI runners, so retry a few times.
for attempt in 1 2 3 4 5; do
    hdiutil create -volname "Driftpanes" -srcfolder "$STAGE" -format UDZO -ov "$DMG" && break
    [ "$attempt" = 5 ] && exit 1
    sleep 5
done
rm -rf "$STAGE"

if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi
echo "Built $DMG"
