#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

APP="${1:-$ROOT_DIR/dist/Relief.app}"
UPDATES="${2:-$ROOT_DIR/dist/updates}"
APPCAST="$UPDATES/appcast.xml"
DERIVED="${RELIEF_DERIVED_DATA:-$(relief_default_derived_data Release)}"
DOWNLOAD_PREFIX="https://github.com/$RELIEF_EXPECTED_GITHUB_REPOSITORY/releases/latest/download/"

fail() {
  printf 'Sparkle verification failed: %s\n' "$1" >&2
  exit 1
}
xml_value() {
  /usr/bin/xmllint --xpath "string($1)" "$APPCAST" 2>/dev/null || true
}

[[ -d "$APP" ]] || fail "missing app bundle $APP"
[[ -f "$APPCAST" ]] || fail "missing appcast $APPCAST"
relief_assert_release_app "$APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" != "1" ]]; then
  relief_assert_notarized_app "$APP"
fi
relief_assert_sparkle_signing_key "$ROOT_DIR" "$APP" "$DERIVED"

INFO="$APP/Contents/Info.plist"
VERSION="$(relief_plist_value CFBundleShortVersionString "$INFO")"
BUILD="$(relief_plist_value CFBundleVersion "$INFO")"
BASE="Relief-$VERSION-$BUILD"
ARCHIVE="$UPDATES/$BASE.zip"
NOTES="$UPDATES/$BASE.md"
[[ -f "$ARCHIVE" ]] || fail "missing archive $ARCHIVE"
[[ -f "$NOTES" ]] || fail "missing release notes $NOTES"
/usr/bin/unzip -tqq "$ARCHIVE" || fail 'update archive is not readable'

ARCHIVE_LIST="$(/usr/bin/unzip -Z1 "$ARCHIVE")"
for path in \
  'Relief.app/Contents/Info.plist' \
  'Relief.app/Contents/MacOS/Relief' \
  'Relief.app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle'
do
  /usr/bin/grep -Fxq "$path" <<<"$ARCHIVE_LIST" || fail "archive is missing $path"
done

ITEM_COUNT="$(/usr/bin/xmllint --xpath 'count(/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"])' "$APPCAST" 2>/dev/null || true)"
[[ "${ITEM_COUNT%.*}" -ge 1 ]] || fail 'appcast has no update items'

APPCAST_VERSION="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="shortVersionString"]')"
APPCAST_BUILD="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="version"]')"
APPCAST_MINIMUM="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="minimumSystemVersion"]')"
APPCAST_URL="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="enclosure"][1]/@url')"
APPCAST_LENGTH="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="enclosure"][1]/@length')"
APPCAST_SIGNATURE="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="enclosure"][1]/@*[local-name()="edSignature"]')"
NOTES_URL="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="releaseNotesLink"]')"
NOTES_LENGTH="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="releaseNotesLink"]/@*[local-name()="length"]')"
NOTES_SIGNATURE="$(xml_value '/*[local-name()="rss"]/*[local-name()="channel"]/*[local-name()="item"][1]/*[local-name()="releaseNotesLink"]/@*[local-name()="edSignature"]')"

[[ "$APPCAST_VERSION" == "$VERSION" ]] || fail 'appcast short version mismatch'
[[ "$APPCAST_BUILD" == "$BUILD" ]] || fail 'appcast build version mismatch'
[[ "$APPCAST_MINIMUM" == "$RELIEF_EXPECTED_MINIMUM_SYSTEM" ]] || fail 'appcast minimum system mismatch'
[[ "$APPCAST_URL" == "$DOWNLOAD_PREFIX$BASE.zip" ]] || fail 'appcast archive URL mismatch'
[[ "$APPCAST_LENGTH" == "$(/usr/bin/stat -f%z "$ARCHIVE")" ]] || fail 'appcast archive length mismatch'
[[ "$APPCAST_SIGNATURE" =~ ^[A-Za-z0-9+/=]{40,}$ ]] || fail 'appcast is missing an EdDSA signature'
[[ "$NOTES_URL" == "$DOWNLOAD_PREFIX$BASE.md" ]] || fail 'appcast release notes URL mismatch'
[[ "$NOTES_LENGTH" == "$(/usr/bin/stat -f%z "$NOTES")" ]] || fail 'release notes length mismatch'
[[ "$NOTES_SIGNATURE" =~ ^[A-Za-z0-9+/=]{40,}$ ]] || fail 'release notes are missing an EdDSA signature'

SIGN_UPDATE="$(relief_resolve_sparkle_tool "$ROOT_DIR" "$DERIVED" sign_update)"
KEY_ARGS=(--account "${RELIEF_SPARKLE_KEY_ACCOUNT:-relief-ed25519}")
if [[ -n "${RELIEF_SPARKLE_PRIVATE_KEY_FILE:-}" ]]; then
  KEY_ARGS=(--ed-key-file "$RELIEF_SPARKLE_PRIVATE_KEY_FILE")
fi
"$SIGN_UPDATE" --verify "${KEY_ARGS[@]}" "$ARCHIVE" "$APPCAST_SIGNATURE" >/dev/null \
  || fail 'Sparkle rejected the update archive signature'
"$SIGN_UPDATE" --verify "${KEY_ARGS[@]}" "$NOTES" "$NOTES_SIGNATURE" >/dev/null \
  || fail 'Sparkle rejected the release notes signature'
"$SIGN_UPDATE" --verify "${KEY_ARGS[@]}" "$APPCAST" >/dev/null \
  || fail 'Sparkle rejected the signed appcast'

DELTA_COUNT="$(/usr/bin/xmllint \
  --xpath 'count(//*[local-name()="enclosure"][@*[local-name()="deltaFrom"]])' \
  "$APPCAST" 2>/dev/null || true)"
[[ "$DELTA_COUNT" =~ ^[0-9]+(\.0*)?$ ]] || fail 'appcast has an invalid delta count'
for ((delta_index = 1; delta_index <= ${DELTA_COUNT%.*}; delta_index++)); do
  DELTA_NODE="(//*[local-name()=\"enclosure\"][@*[local-name()=\"deltaFrom\"]])[$delta_index]"
  DELTA_URL="$(xml_value "$DELTA_NODE/@url")"
  DELTA_LENGTH="$(xml_value "$DELTA_NODE/@length")"
  DELTA_SIGNATURE="$(xml_value "$DELTA_NODE/@*[local-name()=\"edSignature\"]")"
  DELTA_FROM="$(xml_value "$DELTA_NODE/@*[local-name()=\"deltaFrom\"]")"
  DELTA_NAME="${DELTA_URL#"$DOWNLOAD_PREFIX"}"
  [[ "$DELTA_URL" == "$DOWNLOAD_PREFIX$DELTA_NAME" ]] || fail 'delta URL has an unexpected origin'
  [[ "$DELTA_NAME" != */* && "$DELTA_NAME" =~ ^[A-Za-z0-9._-]+\.delta$ ]] \
    || fail 'delta URL has an unsafe artifact name'
  DELTA="$UPDATES/$DELTA_NAME"
  [[ -f "$DELTA" ]] || fail "missing delta $DELTA"
  [[ "$DELTA_LENGTH" == "$(/usr/bin/stat -f%z "$DELTA")" ]] || fail "delta length mismatch: $DELTA_NAME"
  [[ "$DELTA_FROM" =~ ^[1-9][0-9]*$ ]] || fail "invalid delta source build: $DELTA_NAME"
  [[ "$DELTA_SIGNATURE" =~ ^[A-Za-z0-9+/=]{40,}$ ]] || fail "delta signature is missing: $DELTA_NAME"
  "$SIGN_UPDATE" --verify "${KEY_ARGS[@]}" "$DELTA" "$DELTA_SIGNATURE" >/dev/null \
    || fail "Sparkle rejected the delta signature: $DELTA_NAME"
done

EXTRACTED="$(/usr/bin/mktemp -d -t relief-update.XXXXXX)"
trap '/bin/rm -rf "$EXTRACTED"' EXIT
/usr/bin/ditto -x -k "$ARCHIVE" "$EXTRACTED"
EXTRACTED_APP="$EXTRACTED/Relief.app"
relief_assert_release_app "$EXTRACTED_APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" != "1" ]]; then
  relief_assert_notarized_app "$EXTRACTED_APP"
fi

APP_HASH="$(/usr/bin/shasum -a 256 "$APP/Contents/MacOS/Relief" | /usr/bin/awk '{print $1}')"
EXTRACTED_HASH="$(/usr/bin/shasum -a 256 "$EXTRACTED_APP/Contents/MacOS/Relief" | /usr/bin/awk '{print $1}')"
[[ "$APP_HASH" == "$EXTRACTED_HASH" ]] || fail 'archive executable differs from the verified app'

printf 'Verified %s and its signed Sparkle feed.\n' "$BASE"
