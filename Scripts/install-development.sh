#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${RELIEF_DERIVED_DATA_ROOT:-$HOME/Library/Developer/Xcode/DerivedData/Relief}/Development"

"$ROOT_DIR/Scripts/build-icon.sh"
/opt/homebrew/bin/xcodegen generate --spec "$ROOT_DIR/project.yml" --project "$ROOT_DIR"
/usr/bin/xcodebuild \
  -project "$ROOT_DIR/Relief.xcodeproj" \
  -scheme Relief \
  -configuration Debug \
  -destination "platform=macOS,arch=$(/usr/bin/uname -m)" \
  -derivedDataPath "$DERIVED_DATA" \
  build

/usr/bin/ditto "$DERIVED_DATA/Build/Products/Debug/Relief.app" /Applications/Relief.app
/usr/bin/open /Applications/Relief.app
printf 'Installed /Applications/Relief.app\n'

