#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

APP="$ROOT_DIR/dist/Relief.app"
UPDATES="$ROOT_DIR/dist/updates"
PREPARE_ONLY="${RELIEF_NOTARY_PREPARE_ONLY:-0}"
IDENTITY="${RELIEF_CODESIGN_IDENTITY:-$(relief_find_developer_id_identity)}"
[[ -n "$IDENTITY" ]] || relief_fail 'no Developer ID identity is available'
relief_assert_release_app "$APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
VERSION="$(relief_plist_value CFBundleShortVersionString "$APP/Contents/Info.plist")"
BUILD="$(relief_plist_value CFBundleVersion "$APP/Contents/Info.plist")"
DMG="$UPDATES/Relief-$VERSION-$BUILD.dmg"
STAGE="$(/usr/bin/mktemp -d -t relief-dmg.XXXXXX)"
trap '/bin/rm -rf "$STAGE"' EXIT
/bin/mkdir -p "$UPDATES"
/usr/bin/ditto "$APP" "$STAGE/Relief.app"
/bin/ln -s /Applications "$STAGE/Applications"
/bin/rm -f "$DMG"
/usr/bin/hdiutil create -quiet -ov -fs APFS -format UDZO -volname "Relief $VERSION" -srcfolder "$STAGE" "$DMG"
/usr/bin/codesign --sign "$IDENTITY" --timestamp "$DMG"
relief_assert_signed_disk_image "$DMG" "${RELIEF_DEVELOPMENT_TEAM:-}"
if [[ "$PREPARE_ONLY" != "1" ]]; then
  SUBMISSION="$ROOT_DIR/dist/notarization/notary-submit-dmg-$VERSION-$BUILD.json"
  LOG="$ROOT_DIR/dist/notarization/notary-log-dmg-$VERSION-$BUILD.json"
  /bin/mkdir -p "$ROOT_DIR/dist/notarization"
  relief_submit_notarization "$DMG" "$SUBMISSION" "$LOG"
  /usr/bin/xcrun stapler staple "$DMG"
  relief_assert_notarized_disk_image "$DMG" "${RELIEF_DEVELOPMENT_TEAM:-}"
fi
relief_note "Created $DMG"
