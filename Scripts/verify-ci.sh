#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

for script in Scripts/*.sh Scripts/lib/*.sh; do
  /bin/bash -n "$script"
done

/usr/bin/plutil -lint Packaging/*.plist Packaging/*.entitlements Resources/PrivacyInfo.xcprivacy
/usr/bin/swift test
/usr/bin/git diff --check
"$ROOT_DIR/Scripts/build-app.sh"

INFO="$ROOT_DIR/dist/Relief.app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" == "com.relief.mac" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "0.1.0" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO")" == "26.0" ]]
[[ -x "$ROOT_DIR/dist/Relief.app/Contents/MacOS/Relief" ]]
[[ -x "$ROOT_DIR/dist/Relief.app/Contents/MacOS/ReliefAgent" ]]
[[ -f "$ROOT_DIR/dist/Relief.app/Contents/Resources/PrivacyInfo.xcprivacy" ]]
printf 'Relief CI verification passed.\n'

