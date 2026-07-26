#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

APP="$ROOT_DIR/dist/Relief.app"
UPDATES="$ROOT_DIR/dist/updates"
relief_assert_release_app "$APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" != "1" ]]; then
  relief_assert_notarized_app "$APP"
fi
"$ROOT_DIR/Scripts/verify-sparkle-update.sh" "$APP" "$UPDATES"
VERSION="$(relief_plist_value CFBundleShortVersionString "$APP/Contents/Info.plist")"
BUILD="$(relief_plist_value CFBundleVersion "$APP/Contents/Info.plist")"
BASE="Relief-$VERSION-$BUILD"
ARTIFACTS=("$BASE.zip" "$BASE.dmg" "$BASE.md" appcast.xml)
while IFS= read -r artifact; do
  [[ -n "$artifact" ]] || continue
  ARTIFACTS+=("$artifact")
done < <(relief_appcast_delta_artifacts "$UPDATES/appcast.xml")
for artifact in "${ARTIFACTS[@]}"; do
  [[ -f "$UPDATES/$artifact" ]] || relief_fail "missing release artifact: $artifact"
done
if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" == "1" ]]; then
  relief_assert_signed_disk_image "$UPDATES/$BASE.dmg" "${RELIEF_DEVELOPMENT_TEAM:-}"
else
  relief_assert_notarized_disk_image "$UPDATES/$BASE.dmg" "${RELIEF_DEVELOPMENT_TEAM:-}"
fi
(
  cd "$UPDATES"
  /usr/bin/shasum -a 256 "${ARTIFACTS[@]}" >SHA256SUMS
)
MANIFEST="$UPDATES/release.json"
PLIST="$UPDATES/.release.plist"
/usr/bin/plutil -create xml1 "$PLIST"
/usr/bin/plutil -insert schemaVersion -integer 1 "$PLIST"
/usr/bin/plutil -insert product -string Relief "$PLIST"
/usr/bin/plutil -insert artifactStatus -string "$(
  if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" == "1" ]]; then
    printf rehearsal
  else
    printf release
  fi
)" "$PLIST"
/usr/bin/plutil -insert notarized -bool "$(
  if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" == "1" ]]; then
    printf false
  else
    printf true
  fi
)" "$PLIST"
/usr/bin/plutil -insert bundleIdentifier -string "$RELIEF_EXPECTED_BUNDLE_ID" "$PLIST"
/usr/bin/plutil -insert version -string "$VERSION" "$PLIST"
/usr/bin/plutil -insert build -string "$BUILD" "$PLIST"
/usr/bin/plutil -insert minimumSystemVersion -string "$RELIEF_EXPECTED_MINIMUM_SYSTEM" "$PLIST"
/usr/bin/plutil -insert teamIdentifier -string "$(relief_signature_team "$APP")" "$PLIST"
/usr/bin/plutil -insert gitCommit -string "$(/usr/bin/git -C "$ROOT_DIR" rev-parse HEAD)" "$PLIST"
/usr/bin/plutil -insert sourceWorktreeClean -bool "$(
  if [[ -z "$(/usr/bin/git -C "$ROOT_DIR" status --porcelain --untracked-files=normal)" ]]; then
    printf true
  else
    printf false
  fi
)" "$PLIST"
/usr/bin/plutil -insert createdAt -string "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$PLIST"
/usr/bin/plutil -insert artifacts -array "$PLIST"
for artifact in "${ARTIFACTS[@]}"; do
  index="$(/usr/bin/plutil -extract artifacts raw -o - "$PLIST")"
  /usr/bin/plutil -insert "artifacts.$index" -dictionary "$PLIST"
  /usr/bin/plutil -insert "artifacts.$index.name" -string "$artifact" "$PLIST"
  /usr/bin/plutil -insert "artifacts.$index.bytes" -integer "$(/usr/bin/stat -f%z "$UPDATES/$artifact")" "$PLIST"
  /usr/bin/plutil -insert "artifacts.$index.sha256" -string "$(/usr/bin/shasum -a 256 "$UPDATES/$artifact" | /usr/bin/awk '{print $1}')" "$PLIST"
done
/usr/bin/plutil -convert json -r -o "$MANIFEST" "$PLIST"
/bin/rm -f "$PLIST"
relief_note "Created $UPDATES/SHA256SUMS and $MANIFEST"
