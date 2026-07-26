#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

DERIVED_DATA="${RELIEF_DERIVED_DATA:-$(relief_default_derived_data CI)}"
OUTPUT_APP="$ROOT_DIR/dist/Relief.app"
HOST_ARCH="$(/usr/bin/uname -m)"

"$ROOT_DIR/Scripts/build-icon.sh"
/opt/homebrew/bin/xcodegen generate --spec "$ROOT_DIR/project.yml" --project "$ROOT_DIR"

/usr/bin/xcodebuild \
  -quiet \
  -project "$ROOT_DIR/Relief.xcodeproj" \
  -scheme Relief \
  -configuration Release \
  -destination "platform=macOS,arch=$HOST_ARCH" \
  -derivedDataPath "$DERIVED_DATA" \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY=- \
  DEVELOPMENT_TEAM= \
  ENABLE_HARDENED_RUNTIME=NO \
  build

BUILT_APP="$DERIVED_DATA/Build/Products/Release/Relief.app"
[[ -d "$BUILT_APP" ]] || relief_fail "Xcode did not produce $BUILT_APP"
/bin/rm -rf "$OUTPUT_APP"
/bin/mkdir -p "$(dirname "$OUTPUT_APP")"
/usr/bin/ditto "$BUILT_APP" "$OUTPUT_APP"
/usr/bin/codesign --verify --strict --deep --verbose=2 "$OUTPUT_APP"
relief_note "Built certificate-free app at $OUTPUT_APP"

