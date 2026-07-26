# Releasing Relief

Relief uses the same fail-closed distribution shape as Reccy and Delta: a universal Developer ID app, Hardened Runtime, inside-out nested signing, Apple notarization, stapled app and DMG, Sparkle EdDSA signatures, checksums, and a source-bound release manifest.

## Required operator state

- a `Developer ID Application` identity;
- the intended Apple development team;
- a product-specific Sparkle Ed25519 key whose public half is embedded in `Packaging/Relief.app.plist`;
- the team-wide `Reccy Notary` Keychain profile already used by Reccy and
  Delta, or App Store Connect API-key variables;
- a clean worktree on the exact `v<MARKETING_VERSION>` tag for finalization.

Never commit a Sparkle private key, App Store Connect key, Developer ID export, notary credential, or Keychain dump.

## Local verification

```sh
Scripts/verify-ci.sh
```

This validates scripts and property lists, runs all Swift tests, checks the Git diff, builds an ad-hoc Release app with external DerivedData, verifies its nested signature, and checks bundle metadata.

## Rehearsal

```sh
RELIEF_ALLOW_DIRTY=1 Scripts/release.sh prepare
```

The rehearsal requires a real Developer ID identity and product-specific Sparkle public key, builds and validates the universal archive, creates notarization payloads and a signed DMG, but does not contact Apple or publish.

`RELIEF_ALLOW_DIRTY=1` is rehearsal-only. `finalize` rejects a dirty worktree regardless of operator convenience.

## Finalization

```sh
RELIEF_NOTARY_KEYCHAIN_PROFILE="Reccy Notary" \
RELIEF_DEVELOPMENT_TEAM="BJCVJ5G7MJ" \
RELIEF_SPARKLE_KEY_ACCOUNT="relief-ed25519" \
RELIEF_RELEASE_TAG="v<MARKETING_VERSION>" \
Scripts/release.sh finalize
```

The notarization profile is intentionally shared across the three products:
Apple notarization authenticates the developer team, while Relief retains its
own bundle identifier, Developer ID signature, Sparkle key, appcast, and release
artifacts.

Finalization:

1. asserts clean source and exact version/tag agreement;
2. archives and exports a universal Developer ID app;
3. validates nested signatures, runtime, entitlements, privacy, helper, updater, feed URL, and key;
4. submits the app payload to Apple;
5. staples and Gatekeeper-assesses the app;
6. creates the signed Sparkle ZIP and release notes;
7. creates, notarizes, staples, and validates the APFS DMG;
8. generates the signed appcast with phased rollout and LZFSE deltas;
9. writes SHA-256 checksums and `release.json`.

Scripts never create a Git tag, push source, create a GitHub repository, or publish a GitHub release. Those are separate explicit external actions.

## Artifacts

Generated output lives under `dist` and is never hand-edited:

- `Relief.app`
- `Relief.xcarchive`
- `symbols/Relief-<version>-<build>.dSYM.zip`
- `notarization/*.json`
- `updates/Relief-<version>-<build>.zip`
- `updates/Relief-<version>-<build>.dmg`
- `updates/Relief-<version>-<build>.md`
- `updates/appcast.xml`
- `updates/SHA256SUMS`
- `updates/release.json`

## GitHub release automation

The tag workflow is fail-closed behind the repository variable
`RELIEF_RELEASE_AUTOMATION_ENABLED=true`. Enable it only after the protected
`release` environment contains the Developer ID, App Store Connect, team, and
Sparkle private-key secrets declared in `.github/workflows/release.yml`.
Until then, tags intentionally skip publishing instead of producing a partial
or unsigned release.
