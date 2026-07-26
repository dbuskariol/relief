#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

DERIVED="${RELIEF_DERIVED_DATA:-$(relief_default_derived_data Release)}"
APP="$ROOT_DIR/dist/Relief.app"
UPDATES="$ROOT_DIR/dist/updates"
STAGE="$(/usr/bin/mktemp -d -t relief-appcast.XXXXXX)"
trap '/bin/rm -rf "$STAGE"' EXIT
relief_assert_release_app "$APP" "${RELIEF_DEVELOPMENT_TEAM:-}"
if [[ "${RELIEF_ALLOW_UNNOTARIZED_PACKAGE:-0}" != "1" ]]; then
  relief_assert_notarized_app "$APP"
fi
TOOL="$(relief_resolve_sparkle_tool "$ROOT_DIR" "$DERIVED" generate_appcast)"
relief_assert_sparkle_signing_key "$ROOT_DIR" "$APP" "$DERIVED"
for artifact in "$UPDATES"/Relief-*.zip "$UPDATES"/Relief-*.md "$UPDATES"/*.delta; do
  [[ -f "$artifact" ]] && /bin/cp "$artifact" "$STAGE/"
done
[[ -n "$(/usr/bin/find "$STAGE" -name 'Relief-*.zip' -print -quit)" ]] \
  || relief_fail 'no update ZIP exists'
KEY_ARGS=(--account "${RELIEF_SPARKLE_KEY_ACCOUNT:-relief-ed25519}")
if [[ -n "${RELIEF_SPARKLE_PRIVATE_KEY_FILE:-}" ]]; then
  KEY_ARGS=(--ed-key-file "$RELIEF_SPARKLE_PRIVATE_KEY_FILE")
fi
PREFIX="https://github.com/$RELIEF_EXPECTED_GITHUB_REPOSITORY/releases/latest/download/"
"$TOOL" \
  "${KEY_ARGS[@]}" \
  --download-url-prefix "$PREFIX" \
  --release-notes-url-prefix "$PREFIX" \
  --maximum-versions 5 \
  --maximum-deltas 4 \
  --delta-compression lzfse \
  --phased-rollout-interval "${RELIEF_PHASED_ROLLOUT_INTERVAL:-86400}" \
  "$STAGE"
[[ -f "$STAGE/appcast.xml" ]] || relief_fail 'Sparkle did not generate an appcast'
/bin/cp "$STAGE/appcast.xml" "$UPDATES/appcast.xml"
relief_note "Generated signed appcast at $UPDATES/appcast.xml"
