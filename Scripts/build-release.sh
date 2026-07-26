#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

DERIVED_DATA="${RELIEF_DERIVED_DATA:-$(relief_default_derived_data Release)}"
OUTPUT_DIR="${RELIEF_OUTPUT_DIR:-$ROOT_DIR/dist}"
ARCHIVE_PATH="$OUTPUT_DIR/Relief.xcarchive"
EXPORT_PATH="$OUTPUT_DIR/export"
EXPORT_OPTIONS="$OUTPUT_DIR/DeveloperIDExportOptions.plist"
OUTPUT_APP="$OUTPUT_DIR/Relief.app"
IDENTITY="${RELIEF_CODESIGN_IDENTITY:-$(relief_find_developer_id_identity)}"

[[ -n "$IDENTITY" ]] || relief_fail 'no Developer ID Application identity is available'
"$ROOT_DIR/Scripts/build-icon.sh"
/opt/homebrew/bin/xcodegen generate --spec "$ROOT_DIR/project.yml" --project "$ROOT_DIR"
/bin/mkdir -p "$OUTPUT_DIR"
/bin/rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"

ARGS=(
  -project "$ROOT_DIR/Relief.xcodeproj"
  -scheme Relief
  -configuration Release
  -destination "generic/platform=macOS"
  -derivedDataPath "$DERIVED_DATA"
  -archivePath "$ARCHIVE_PATH"
  CODE_SIGN_STYLE=Manual
  CODE_SIGN_IDENTITY="$IDENTITY"
)
if [[ -n "${RELIEF_DEVELOPMENT_TEAM:-}" ]]; then
  ARGS+=(DEVELOPMENT_TEAM="$RELIEF_DEVELOPMENT_TEAM")
fi
/usr/bin/xcodebuild "${ARGS[@]}" clean archive

BUILT_APP="$ARCHIVE_PATH/Products/Applications/Relief.app"
[[ -d "$BUILT_APP" ]] || relief_fail 'Xcode did not archive Relief.app'
TEAM="$(relief_signature_team "$BUILT_APP")"
[[ -n "$TEAM" && "$TEAM" != "not set" ]] || relief_fail 'archive has no signing team'

/bin/rm -f "$EXPORT_OPTIONS"
/usr/bin/plutil -create xml1 "$EXPORT_OPTIONS"
/usr/bin/plutil -insert method -string developer-id "$EXPORT_OPTIONS"
/usr/bin/plutil -insert signingStyle -string manual "$EXPORT_OPTIONS"
/usr/bin/plutil -insert teamID -string "$TEAM" "$EXPORT_OPTIONS"
/usr/bin/plutil -insert signingCertificate -string "$IDENTITY" "$EXPORT_OPTIONS"
/usr/bin/xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS"

[[ -d "$EXPORT_PATH/Relief.app" ]] || relief_fail 'Developer ID export did not produce Relief.app'
/bin/rm -rf "$OUTPUT_APP"
/usr/bin/ditto "$EXPORT_PATH/Relief.app" "$OUTPUT_APP"
relief_assert_release_app "$OUTPUT_APP" "${RELIEF_DEVELOPMENT_TEAM:-}"

VERSION="$(relief_plist_value CFBundleShortVersionString "$OUTPUT_APP/Contents/Info.plist")"
BUILD="$(relief_plist_value CFBundleVersion "$OUTPUT_APP/Contents/Info.plist")"
DSYM="$ARCHIVE_PATH/dSYMs/Relief.app.dSYM"
[[ -d "$DSYM" ]] || relief_fail 'release archive has no dSYM'
/bin/mkdir -p "$OUTPUT_DIR/symbols"
/usr/bin/ditto -c -k --keepParent "$DSYM" "$OUTPUT_DIR/symbols/Relief-$VERSION-$BUILD.dSYM.zip"
relief_note "Built universal Developer ID app at $OUTPUT_APP"

