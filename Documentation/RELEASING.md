# Releasing Relief

Relief uses the shared, fail-closed CI and release pipeline in [`dbuskariol/macos-release-kit`](https://github.com/dbuskariol/macos-release-kit) (`.github/workflows/ci.yml` and `.github/workflows/release.yml`).

Every release produces a universal (`arm64` + `x86_64`) Developer ID-signed `.app` with Hardened Runtime, Apple notarization and stapling for both the app and `.dmg`, an EdDSA-signed Sparkle 2 `.zip` and `appcast.xml`, `SHA256SUMS`, `release.json`, and archived dSYMs/notarization logs.

## Required GitHub Secrets (`release` environment)

Configure these secrets in the protected `release` GitHub Actions environment:

| Secret | Purpose |
| :--- | :--- |
| `DEVELOPER_ID_P12_BASE64` | Base64-encoded Developer ID Application `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | Password for the `.p12` |
| `APPLE_DEVELOPMENT_TEAM` | 10-character Apple Team ID |
| `APP_STORE_CONNECT_KEY_P8_BASE64` | Base64-encoded App Store Connect API `.p8` key |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API Key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect API Issuer ID |
| `SPARKLE_PRIVATE_KEY_BASE64` | Base64-encoded Sparkle 2 EdDSA private key matching `SUPublicEDKey` in `Packaging/Relief.app.plist` |

Never commit a Sparkle private key, App Store Connect key, Developer ID export, notary credential, or Keychain dump.

## Local verification

Before tagging a release, verify locally:

```sh
make verify
```

This regenerates `Relief.xcodeproj` from `project.yml`, runs the `ReliefCoreTests` suite, checks `git diff --check`, and builds an unsigned universal (`arm64` + `x86_64`) Release app with external DerivedData.

## Cutting a release

1. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` and regenerate `Relief.xcodeproj` (`make generate`).
2. Update `Documentation/RELEASE_NOTES.md` for the new version.
3. Run `make verify` (and `swift test`) and commit the release preparation changes on `main`.
4. Tag and push:
   ```sh
   git tag v<MARKETING_VERSION>
   git push origin v<MARKETING_VERSION>
   ```
5. GitHub Actions (`.github/workflows/release.yml` → `macos-release-kit/.github/workflows/release-macos.yml@main`) automatically:
   - imports the Developer ID certificate into an ephemeral keychain;
   - builds and validates the signed universal Release `.app` and archives dSYMs;
   - notarizes and staples `Relief.app` via `notarytool`;
   - packages the Sparkle 2 `.zip` and generates the EdDSA-signed `appcast.xml`;
   - creates, signs, notarizes, staples, and mount-verifies the `.dmg`;
   - writes `SHA256SUMS` and `release.json`;
   - uploads notarization logs, dSYMs, and manifests as workflow artifacts;
   - publishes the GitHub Release; and
   - destroys all temporary signing and notarization credentials.
