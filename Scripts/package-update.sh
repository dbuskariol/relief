#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

APP="$ROOT_DIR/dist/Relief.app"
UPDATES="$ROOT_DIR/dist/updates"
NOTES_SOURCE="$ROOT_DIR/Documentation/RELEASE_NOTES.md"
if [[ "${RELIEF_SKIP_BUILD:-0}" != "1" ]]; then
  "$ROOT_DIR/Scripts/build-release.sh"
fi
relief_assert_release_app "$APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" != "1" ]]; then
  relief_assert_notarized_app "$APP"
fi
VERSION="$(relief_plist_value CFBundleShortVersionString "$APP/Contents/Info.plist")"
BUILD="$(relief_plist_value CFBundleVersion "$APP/Contents/Info.plist")"
[[ "$(/usr/bin/sed -n '1p' "$NOTES_SOURCE")" == "# Relief $VERSION" ]] \
  || relief_fail 'release notes version does not match the app'
/bin/mkdir -p "$UPDATES"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$UPDATES/Relief-$VERSION-$BUILD.zip"
/bin/cp "$NOTES_SOURCE" "$UPDATES/Relief-$VERSION-$BUILD.md"
/usr/bin/unzip -tqq "$UPDATES/Relief-$VERSION-$BUILD.zip"
relief_note "Packaged Sparkle update ZIP"

