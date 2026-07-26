#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

APP="$ROOT_DIR/dist/Relief.app"
OUTPUT="$ROOT_DIR/dist/notarization"
PREPARE_ONLY="${RELIEF_NOTARY_PREPARE_ONLY:-0}"
relief_assert_release_app "$APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
VERSION="$(relief_plist_value CFBundleShortVersionString "$APP/Contents/Info.plist")"
BUILD="$(relief_plist_value CFBundleVersion "$APP/Contents/Info.plist")"
ARCHIVE="$OUTPUT/Relief-$VERSION-$BUILD-notarization.zip"
/bin/mkdir -p "$OUTPUT"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
/usr/bin/unzip -tqq "$ARCHIVE"
if [[ "$PREPARE_ONLY" == "1" ]]; then
  RELIEF_NOTARY_PREPARE_ONLY=1 "$ROOT_DIR/Scripts/create-dmg.sh"
  relief_note 'Prepared notarization payloads without contacting Apple'
  exit 0
fi
relief_submit_notarization \
  "$ARCHIVE" \
  "$OUTPUT/notary-submit-app-$VERSION-$BUILD.json" \
  "$OUTPUT/notary-log-app-$VERSION-$BUILD.json"
/usr/bin/xcrun stapler staple "$APP"
relief_assert_notarized_app "$APP"
RELIEF_SKIP_BUILD=1 "$ROOT_DIR/Scripts/package-update.sh"
"$ROOT_DIR/Scripts/create-dmg.sh"
relief_note 'Notarized and stapled app and disk image'

