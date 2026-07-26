#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/relief-release.sh"

MODE="${1:-prepare}"
[[ "$MODE" == "prepare" || "$MODE" == "finalize" ]] \
  || { printf 'Usage: Scripts/release.sh [prepare|finalize]\n' >&2; exit 64; }
if [[ "$MODE" == "finalize" ]]; then
  [[ "${RELIEF_ALLOW_DIRTY:-0}" != "1" ]] \
    || relief_fail 'final releases can never be built from a dirty worktree'
  export RELIEF_REQUIRE_RELEASE_TAG=1
fi
relief_assert_clean_worktree "$ROOT_DIR"
IFS=$'\t' read -r VERSION BUILD < <(relief_assert_release_metadata "$ROOT_DIR")
relief_note "Preparing Relief $VERSION ($BUILD) in $MODE mode"
"$ROOT_DIR/Scripts/build-release.sh"
if [[ "$MODE" == "prepare" ]]; then
  RELIEF_NOTARY_PREPARE_ONLY=1 "$ROOT_DIR/Scripts/notarize-release.sh"
  RELIEF_SKIP_BUILD=1 RELIEF_ALLOW_UNNOTARIZED_PACKAGE=1 "$ROOT_DIR/Scripts/package-update.sh"
  RELIEF_ALLOW_UNNOTARIZED_PACKAGE=1 "$ROOT_DIR/Scripts/generate-appcast.sh"
  RELIEF_ALLOW_UNNOTARIZED_PACKAGE=1 "$ROOT_DIR/Scripts/create-release-manifest.sh"
  relief_note 'Release rehearsal passed without contacting Apple or publishing'
  exit 0
fi
"$ROOT_DIR/Scripts/notarize-release.sh"
"$ROOT_DIR/Scripts/generate-appcast.sh"
"$ROOT_DIR/Scripts/create-release-manifest.sh"
relief_note 'Release candidate is signed, notarized, stapled, update-signed, and ready to publish'
