#!/bin/bash
# Builds "Driftpanes.app" and "Driftpanes Agent.app" (universal, release) into ~/Library/Caches/Driftpane/dist/.
# Build output lives outside the repo: iCloud Drive tags files with Finder metadata, which codesign refuses.
#   SIGN_IDENTITY   signing identity; default: Developer ID Application, else Apple Development, else ad-hoc.
#                   Screen Recording and Accessibility grants follow it, so keep to one.
#   NOTARY_PROFILE  a `notarytool store-credentials` profile. When set, both apps are notarized and stapled.
#   VERSION         default 0.1.0
#   DIST            where the apps go; use another folder for trial builds
set -euo pipefail
cd "$(dirname "$0")/.."

CACHE="$HOME/Library/Caches/Driftpane"
DIST="${DIST:-$CACHE/dist}"
VERSION="${VERSION:-0.1.0}"

identity() { security find-identity -v -p codesigning | awk -v kind="$1" 'index($0, kind) {print $2; exit}'; }
TIMESTAMP=--timestamp=none
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="$(identity "Developer ID Application")"
  if [ -n "$SIGN_IDENTITY" ]; then TIMESTAMP=--timestamp; else SIGN_IDENTITY="$(identity "Apple Development")"; fi
elif [[ "$SIGN_IDENTITY" == "Developer ID"* ]]; then
  TIMESTAMP=--timestamp
fi

BUILD=(swift build -c release --arch arm64 --arch x86_64 --scratch-path "$CACHE/build")
"${BUILD[@]}"
BIN="$("${BUILD[@]}" --show-bin-path)"

bundle() { # executable, app name, bundle ID, icon, menu bar only, extra resource, entitlements (for the microphone)
  local app="$DIST/$2.app" microphone=""
  if [ -n "${7:-}" ]; then microphone="<key>NSMicrophoneUsageDescription</key><string>For apps on the other Mac, while you turn Microphone on.</string>"; fi
  rm -rf "${app:?}"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  ditto --norsrc --noextattr "$BIN/$1" "$app/Contents/MacOS/$1"
  ditto --norsrc --noextattr "Resources/$4.icns" "$app/Contents/Resources/AppIcon.icns"
  if [ -n "${6:-}" ]; then ditto --norsrc --noextattr "$6" "$app/Contents/Resources/$(basename "$6")"; fi
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$1</string>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundleName</key><string>$2</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><$5/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Driftpanes connects your Macs over the local network.</string>
  <key>NSDesktopFolderUsageDescription</key><string>For files you drag between your Macs.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>For files you drag between your Macs.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>For files you drag between your Macs.</string>
  <key>NSBonjourServices</key><array><string>_driftpane._tcp</string></array>
  $microphone
</dict></plist>
PLIST
  # The hardened runtime keeps the microphone away without its entitlement.
  codesign --force --options runtime "$TIMESTAMP" ${7:+--entitlements "$7"} --sign "${SIGN_IDENTITY:--}" "$app"
  codesign --verify --strict "$app"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$app" "$DIST/$2.zip"
    xcrun notarytool submit "$DIST/$2.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
  fi
  # The zip carries the app to the other Mac intact.
  ditto -c -k --keepParent "$app" "$DIST/$2.zip"
  echo "Built $app"
}

bundle DriftAgent "Driftpanes Agent" com.mpconsulting.DriftpaneAgent agent true
# The client can install the agent on other Macs.
bundle DriftClient "Driftpanes" com.mpconsulting.Driftpane client false "$DIST/Driftpanes Agent.zip" Resources/client.entitlements
