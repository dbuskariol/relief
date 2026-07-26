#!/usr/bin/env bash

if [[ -n "${RELIEF_RELEASE_LIB_LOADED:-}" ]]; then
  return 0
fi
readonly RELIEF_RELEASE_LIB_LOADED=1

readonly RELIEF_EXPECTED_BUNDLE_ID="com.relief.mac"
readonly RELIEF_EXPECTED_MINIMUM_SYSTEM="26.0"
readonly RELIEF_EXPECTED_GITHUB_REPOSITORY="${RELIEF_GITHUB_REPOSITORY:-dbuskariol/relief}"
readonly RELIEF_EXPECTED_FEED_URL="https://github.com/$RELIEF_EXPECTED_GITHUB_REPOSITORY/releases/latest/download/appcast.xml"

relief_fail() {
  printf 'Relief release error: %s\n' "$*" >&2
  exit 1
}

relief_note() {
  printf '==> %s\n' "$*"
}

relief_default_derived_data() {
  local suffix="${1:-Build}"
  printf '%s\n' "${RELIEF_DERIVED_DATA_ROOT:-$HOME/Library/Developer/Xcode/DerivedData/Relief}/$suffix"
}

relief_plist_value() {
  /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null || true
}

relief_json_value() {
  /usr/bin/plutil -extract "$1" raw -o - "$2" 2>/dev/null || true
}

relief_appcast_delta_artifacts() {
  local appcast="$1"
  local download_prefix="https://github.com/$RELIEF_EXPECTED_GITHUB_REPOSITORY/releases/latest/download/"
  local attributes line url artifact
  [[ -f "$appcast" ]] || relief_fail "missing appcast: $appcast"
  attributes="$(/usr/bin/xmllint \
    --xpath '//*[local-name()="enclosure"][@*[local-name()="deltaFrom"]]/@url' \
    "$appcast" 2>/dev/null || true)"
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    url="$(/usr/bin/sed -E 's/^[[:space:]]*url="([^"]+)"[[:space:]]*$/\1/' <<<"$line")"
    [[ "$url" == "$download_prefix"* ]] \
      || relief_fail "unexpected Sparkle delta URL: $url"
    artifact="${url#"$download_prefix"}"
    [[ "$artifact" != */* && "$artifact" =~ ^[A-Za-z0-9._-]+\.delta$ ]] \
      || relief_fail "unsafe Sparkle delta artifact name: $artifact"
    printf '%s\n' "$artifact"
  done <<<"$attributes"
}

relief_find_developer_id_identity() {
  /usr/bin/security find-identity -v -p codesigning 2>/dev/null \
    | /usr/bin/awk -F\" '/Developer ID Application/ { print $2; exit }'
}

relief_generate_xcode_project() {
  local root="$1"
  local xcodegen="${RELIEF_XCODEGEN:-}"
  if [[ -z "$xcodegen" ]]; then
    xcodegen="$(command -v xcodegen || true)"
  fi
  [[ -x "$xcodegen" ]] || relief_fail 'XcodeGen is required but was not found on PATH'
  "$xcodegen" generate --spec "$root/project.yml" --project "$root"
}

relief_codesign_details() {
  /usr/bin/codesign -dvvv --verbose=4 "$1" 2>&1
}

relief_signature_team() {
  /usr/bin/awk -F= '/^TeamIdentifier=/{print $2; exit}' <<<"$(relief_codesign_details "$1")"
}

relief_assert_clean_worktree() {
  local root="$1"
  if [[ "${RELIEF_ALLOW_DIRTY:-0}" == "1" ]]; then
    return
  fi
  [[ -z "$(/usr/bin/git -C "$root" status --porcelain --untracked-files=normal)" ]] \
    || relief_fail 'the worktree is dirty; shipping releases require exact committed source'
}

relief_assert_release_metadata() {
  local root="$1"
  local settings version build heading tag
  settings="$(/usr/bin/xcodebuild -project "$root/Relief.xcodeproj" -scheme Relief -configuration Release -showBuildSettings 2>/dev/null)"
  version="$(/usr/bin/awk '/MARKETING_VERSION =/{print $3; exit}' <<<"$settings")"
  build="$(/usr/bin/awk '/CURRENT_PROJECT_VERSION =/{print $3; exit}' <<<"$settings")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]] \
    || relief_fail "invalid MARKETING_VERSION: ${version:-missing}"
  [[ "$build" =~ ^[1-9][0-9]*$ ]] \
    || relief_fail "CURRENT_PROJECT_VERSION must be positive: ${build:-missing}"
  heading="$(/usr/bin/sed -n '1p' "$root/Documentation/RELEASE_NOTES.md" 2>/dev/null || true)"
  [[ "$heading" == "# Relief $version" ]] || relief_fail "release notes must start with '# Relief $version'"
  tag="${RELIEF_RELEASE_TAG:-}"
  if [[ -n "$tag" ]]; then
    [[ "$tag" == "v$version" ]] || relief_fail "release tag $tag does not match v$version"
  elif [[ "${RELIEF_REQUIRE_RELEASE_TAG:-0}" == "1" ]]; then
    relief_fail "shipping requires the exact v$version tag"
  fi
  printf '%s\t%s\n' "$version" "$build"
}

relief_assert_developer_id_signature() {
  local path="$1"
  local expected_team="${2:-}"
  local require_hardened_runtime="${3:-0}"
  local details team
  /usr/bin/codesign --verify --strict --verbose=2 "$path" \
    || relief_fail "invalid signature: $path"
  details="$(relief_codesign_details "$path")"
  /usr/bin/grep -q '^Authority=Developer ID Application:' <<<"$details" \
    || relief_fail "Developer ID Application did not sign $path"
  /usr/bin/grep -q '^Timestamp=' <<<"$details" \
    || relief_fail "trusted timestamp missing from $path"
  if [[ "$require_hardened_runtime" == "1" ]]; then
    /usr/bin/grep -Eq '^CodeDirectory .*flags=.*\(runtime\)' <<<"$details" \
      || relief_fail "Hardened Runtime missing from $path"
  fi
  team="$(relief_signature_team "$path")"
  [[ -n "$team" && "$team" != "not set" ]] || relief_fail "team identifier missing from $path"
  if [[ -n "$expected_team" && "$team" != "$expected_team" ]]; then
    relief_fail "signature team $team does not match $expected_team"
  fi
}

relief_assert_release_app() {
  local app="$1"
  local expected_team="${2:-}"
  local info executable agent_plist architectures agent_architectures key entitlements version build team sparkle_code
  [[ -d "$app" ]] || relief_fail "app not found: $app"
  info="$app/Contents/Info.plist"
  /usr/bin/plutil -lint "$info" >/dev/null || relief_fail 'invalid app Info.plist'
  [[ "$(relief_plist_value CFBundleIdentifier "$info")" == "$RELIEF_EXPECTED_BUNDLE_ID" ]] \
    || relief_fail 'unexpected bundle identifier'
  [[ "$(relief_plist_value LSMinimumSystemVersion "$info")" == "$RELIEF_EXPECTED_MINIMUM_SYSTEM" ]] \
    || relief_fail 'unexpected minimum macOS version'
  version="$(relief_plist_value CFBundleShortVersionString "$info")"
  build="$(relief_plist_value CFBundleVersion "$info")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]] \
    || relief_fail "invalid app version: ${version:-missing}"
  [[ "$build" =~ ^[1-9][0-9]*$ ]] \
    || relief_fail "invalid app build: ${build:-missing}"
  [[ "$(relief_plist_value SUFeedURL "$info")" == "$RELIEF_EXPECTED_FEED_URL" ]] \
    || relief_fail 'unexpected Sparkle feed URL'
  [[ "$(relief_plist_value SURequireSignedFeed "$info")" == "true" ]] \
    || relief_fail 'signed Sparkle feeds are not required'
  [[ "$(relief_plist_value SUVerifyUpdateBeforeExtraction "$info")" == "true" ]] \
    || relief_fail 'update verification before extraction is disabled'
  key="$(relief_plist_value SUPublicEDKey "$info")"
  [[ "$key" != "REPLACE_WITH_RELIEF_SPARKLE_PUBLIC_KEY" && "$key" =~ ^[A-Za-z0-9+/=]{40,}$ ]] \
    || relief_fail 'a product-specific Sparkle public key has not been embedded'
  executable="$app/Contents/MacOS/Relief"
  [[ -x "$executable" && -x "$app/Contents/Resources/ReliefAgent" ]] \
    || relief_fail 'app or scheduled runner executable is missing'
  agent_plist="$app/Contents/Library/LaunchAgents/com.relief.mac.agent.plist"
  /usr/bin/plutil -lint "$agent_plist" >/dev/null \
    || relief_fail 'scheduled runner LaunchAgent plist is missing or invalid'
  [[ "$(relief_plist_value BundleProgram "$agent_plist")" == "Contents/Resources/ReliefAgent" ]] \
    || relief_fail 'scheduled runner LaunchAgent points to an unexpected executable'
  [[ -f "$app/Contents/Resources/PrivacyInfo.xcprivacy" ]] \
    || relief_fail 'privacy manifest is missing'
  /usr/bin/plutil -lint "$app/Contents/Resources/PrivacyInfo.xcprivacy" >/dev/null \
    || relief_fail 'privacy manifest is invalid'
  [[ "$(relief_plist_value NSPrivacyTracking "$app/Contents/Resources/PrivacyInfo.xcprivacy")" == "false" ]] \
    || relief_fail 'privacy manifest unexpectedly declares tracking'
  [[ "$(/usr/bin/plutil -extract NSPrivacyCollectedDataTypes raw -o - "$app/Contents/Resources/PrivacyInfo.xcprivacy")" == "0" ]] \
    || relief_fail 'privacy manifest unexpectedly declares collected data'
  [[ -f "$app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" ]] \
    || relief_fail 'Sparkle framework is missing'
  /usr/bin/codesign --verify --strict --deep --verbose=2 "$app" \
    || relief_fail 'nested app signature verification failed'
  relief_assert_developer_id_signature "$app" "$expected_team" 1
  team="$(relief_signature_team "$app")"
  relief_assert_developer_id_signature "$app/Contents/Resources/ReliefAgent" "$team" 1
  for sparkle_code in \
    "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc" \
    "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc" \
    "$app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate" \
    "$app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" \
    "$app/Contents/Frameworks/Sparkle.framework"
  do
    [[ -e "$sparkle_code" ]] || relief_fail "embedded Sparkle code is missing: $sparkle_code"
    relief_assert_developer_id_signature "$sparkle_code" "$team" 1
  done
  architectures="$(/usr/bin/lipo -archs "$executable")"
  [[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]] \
    || relief_fail "release is not universal: $architectures"
  agent_architectures="$(/usr/bin/lipo -archs "$app/Contents/Resources/ReliefAgent")"
  [[ " $agent_architectures " == *" arm64 "* && " $agent_architectures " == *" x86_64 "* ]] \
    || relief_fail "scheduled runner is not universal: $agent_architectures"
  entitlements="$(/usr/bin/mktemp -t relief-entitlements.XXXXXX)"
  /usr/bin/codesign -d --entitlements :- "$app" >"$entitlements" 2>/dev/null \
    || { /bin/rm -f "$entitlements"; relief_fail 'cannot inspect entitlements'; }
  [[ "$(relief_plist_value com.apple.security.get-task-allow "$entitlements")" != "true" ]] \
    || { /bin/rm -f "$entitlements"; relief_fail 'release contains get-task-allow'; }
  [[ "$(relief_plist_value com.apple.security.cs.disable-library-validation "$entitlements")" != "true" ]] \
    || { /bin/rm -f "$entitlements"; relief_fail 'release disables library validation'; }
  /bin/rm -f "$entitlements"
}

relief_assert_notarized_app() {
  local app="$1"
  /usr/bin/xcrun stapler validate "$app" >/dev/null || relief_fail 'stapled app ticket is invalid'
  /usr/sbin/spctl --assess --type execute --verbose=4 "$app" || relief_fail 'Gatekeeper rejected the app'
}

relief_assert_signed_disk_image() {
  local disk_image="$1"
  local expected_team="${2:-}"

  [[ -f "$disk_image" ]] || relief_fail "disk image not found: $disk_image"
  /usr/bin/hdiutil verify "$disk_image" >/dev/null \
    || relief_fail 'the disk image failed its integrity check'
  relief_assert_developer_id_signature "$disk_image" "$expected_team"
}

relief_assert_notarized_disk_image() {
  local disk_image="$1"
  local expected_team="${2:-}"

  relief_assert_signed_disk_image "$disk_image" "$expected_team"
  /usr/bin/xcrun stapler validate "$disk_image" >/dev/null \
    || relief_fail 'the disk image does not contain a valid stapled notarization ticket'
  /usr/sbin/spctl \
    --assess \
    --type open \
    --context context:primary-signature \
    --verbose=4 \
    "$disk_image" \
    || relief_fail 'Gatekeeper rejected the disk image'
}

relief_resolve_sparkle_tool() {
  local root="$1"
  local derived="$2"
  local tool="$3"
  local path="$derived/SourcePackages/artifacts/sparkle/Sparkle/bin/$tool"
  if [[ ! -x "$path" ]]; then
    /usr/bin/xcodebuild \
      -project "$root/Relief.xcodeproj" \
      -scheme Relief \
      -configuration Release \
      -destination 'generic/platform=macOS' \
      -derivedDataPath "$derived" \
      -resolvePackageDependencies >/dev/null
  fi
  [[ -x "$path" ]] || relief_fail "Sparkle tool unavailable: $tool"
  printf '%s\n' "$path"
}

relief_assert_sparkle_signing_key() {
  local root="$1"
  local app="$2"
  local derived_data="$3"
  local embedded_key actual_key generate_keys
  embedded_key="$(relief_plist_value SUPublicEDKey "$app/Contents/Info.plist")"

  if [[ -n "${RELIEF_SPARKLE_PRIVATE_KEY_FILE:-}" ]]; then
    [[ -f "$RELIEF_SPARKLE_PRIVATE_KEY_FILE" ]] \
      || relief_fail "Sparkle private key file is missing: $RELIEF_SPARKLE_PRIVATE_KEY_FILE"
    actual_key="$(/usr/bin/xcrun swift "$root/Scripts/sparkle-public-key.swift" "$RELIEF_SPARKLE_PRIVATE_KEY_FILE")" \
      || relief_fail 'unable to derive the Sparkle public key'
  else
    generate_keys="$(relief_resolve_sparkle_tool "$root" "$derived_data" generate_keys)"
    actual_key="$("$generate_keys" --account "${RELIEF_SPARKLE_KEY_ACCOUNT:-relief-ed25519}" -p 2>/dev/null)" \
      || relief_fail 'unable to read the Sparkle signing key from Keychain'
  fi
  [[ "$actual_key" == "$embedded_key" ]] \
    || relief_fail 'the Sparkle signing key does not match SUPublicEDKey embedded in Relief'
}

RELIEF_NOTARY_ARGS=()

relief_configure_notary_credentials() {
  RELIEF_NOTARY_ARGS=()
  if [[ -n "${RELIEF_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    RELIEF_NOTARY_ARGS=(--keychain-profile "$RELIEF_NOTARY_KEYCHAIN_PROFILE")
  elif [[ -n "${RELIEF_NOTARY_KEY_PATH:-}" && -n "${RELIEF_NOTARY_KEY_ID:-}" && -n "${RELIEF_NOTARY_ISSUER_ID:-}" ]]; then
    [[ -f "$RELIEF_NOTARY_KEY_PATH" ]] || relief_fail 'App Store Connect API key file is missing'
    RELIEF_NOTARY_ARGS=(--key "$RELIEF_NOTARY_KEY_PATH" --key-id "$RELIEF_NOTARY_KEY_ID" --issuer "$RELIEF_NOTARY_ISSUER_ID")
  else
    relief_fail 'configure RELIEF_NOTARY_KEYCHAIN_PROFILE or App Store Connect API-key variables'
  fi
}

relief_submit_notarization() {
  local artifact="$1"
  local submission="$2"
  local log="$3"
  local id status log_status
  relief_configure_notary_credentials
  /usr/bin/xcrun notarytool submit "$artifact" "${RELIEF_NOTARY_ARGS[@]}" --wait --output-format json >"$submission"
  id="$(relief_json_value id "$submission")"
  status="$(relief_json_value status "$submission")"
  [[ -n "$id" ]] || relief_fail 'notary service returned no submission ID'
  /usr/bin/xcrun notarytool log "$id" "$log" "${RELIEF_NOTARY_ARGS[@]}" >/dev/null
  log_status="$(relief_json_value status "$log")"
  [[ "$status" == "Accepted" && "$log_status" == "Accepted" ]] \
    || relief_fail "notarization failed; inspect $log"
}
