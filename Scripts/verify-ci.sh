#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

for script in Scripts/*.sh Scripts/lib/*.sh; do
  /bin/bash -n "$script"
done

# A notarization staple changes the app bundle. The final ZIP and its signed
# appcast must therefore be produced in this order or Sparkle will reject it.
FINAL_NOTARY_LINE="$(/usr/bin/grep -nFx '"$ROOT_DIR/Scripts/notarize-release.sh"' Scripts/release.sh | /usr/bin/cut -d: -f1)"
FINAL_APPCAST_LINE="$(/usr/bin/grep -nFx '"$ROOT_DIR/Scripts/generate-appcast.sh"' Scripts/release.sh | /usr/bin/cut -d: -f1)"
FINAL_MANIFEST_LINE="$(/usr/bin/grep -nFx '"$ROOT_DIR/Scripts/create-release-manifest.sh"' Scripts/release.sh | /usr/bin/cut -d: -f1)"
[[ -n "$FINAL_NOTARY_LINE" && -n "$FINAL_APPCAST_LINE" && -n "$FINAL_MANIFEST_LINE" ]]
(( FINAL_NOTARY_LINE < FINAL_APPCAST_LINE && FINAL_APPCAST_LINE < FINAL_MANIFEST_LINE ))
/usr/bin/grep -Fq 'relief_appcast_delta_artifacts "$UPDATES/appcast.xml"' Scripts/create-release-manifest.sh
/usr/bin/grep -Fq 'dist/updates/*.delta' .github/workflows/release.yml
/usr/bin/grep -Fq 'Sparkle rejected the delta signature' Scripts/verify-sparkle-update.sh

/usr/bin/plutil -lint Packaging/*.plist Packaging/*.entitlements Resources/PrivacyInfo.xcprivacy
/usr/bin/swift test
/usr/bin/git diff --check
"$ROOT_DIR/Scripts/build-app.sh"

INFO="$ROOT_DIR/dist/Relief.app/Contents/Info.plist"
EXPECTED_VERSION="$(/usr/bin/awk '/MARKETING_VERSION:/ { print $2; exit }' "$ROOT_DIR/project.yml")"
[[ -n "$EXPECTED_VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" == "com.relief.mac" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "$EXPECTED_VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO")" == "26.0" ]]
[[ -x "$ROOT_DIR/dist/Relief.app/Contents/MacOS/Relief" ]]
[[ -x "$ROOT_DIR/dist/Relief.app/Contents/Resources/ReliefAgent" ]]
AGENT_PLIST="$ROOT_DIR/dist/Relief.app/Contents/Library/LaunchAgents/com.relief.mac.agent.plist"
[[ "$(/usr/bin/plutil -extract BundleProgram raw -o - "$AGENT_PLIST")" == "Contents/Resources/ReliefAgent" ]]
[[ -f "$ROOT_DIR/dist/Relief.app/Contents/Resources/PrivacyInfo.xcprivacy" ]]
printf 'Relief CI verification passed.\n'
