# AGENTS.md

This guide applies to the complete Relief repository. Direct user instructions take precedence.

## Product invariants

- Relief is a native macOS 26+ disk-space analyzer and cleanup manager built with Swift 6, SwiftUI, Observation, AppKit, Service Management, CryptoKit, Foundation, IOKit power sources, OSLog signposts, and Sparkle.
- File names, paths, metadata, hashes, snapshots, rules, and history remain local. Do not add telemetry, analytics, uploaded diagnostics, ads, accounts, or a cloud scan path.
- An ordinary scan is metadata-only. Content hashing is an explicit duplicate-analysis workflow and never blocks primary scan completion.
- Saved scans are immutable historical evidence. Revalidate the live filesystem before every cleanup mutation.
- Relief never permanently deletes files and never empties Trash. Protected paths, selected-root containment, changed-file checks, and item/byte caps are correctness requirements.
- Scheduled cleanup uses the signed, embedded `SMAppService` LaunchAgent and security-scoped bookmarks. Do not install legacy plist files manually or add a privileged helper.
- Shipping artifacts are universal `arm64` and `x86_64`, Developer ID-signed with Hardened Runtime, notarized, stapled, Gatekeeper-assessed, Sparkle-signed, and provenance-bound.

## Native Mac quality

- Target macOS 26 only; do not add availability branches or compatibility UI for older macOS versions.
- Use standard windows, sidebars, tables, inspectors, menus, file panels, Settings, sheets, alerts, keyboard commands, Finder reveal, Trash, Service Management, and accessibility semantics.
- Keyboard, VoiceOver, increased contrast, reduced motion, window resizing, dark/light appearance, and focus behavior are first-class. Icon-only controls need stable accessibility labels and help text; decorative icons should be hidden from accessibility.
- Establish one visual primary action and one authoritative presentation of status, progress, validation, errors, and confirmation per context.
- Reuse `PageScaffold`, `ReliefCard`, `StatPanel`, `StateBadge`, `SizeBar`, and product theme components. Introduce a new abstraction only when it removes real duplication.
- Avoid custom chrome when a current system control carries the correct Mac behavior.

## Performance

- Keep metadata enumeration, aggregation, hashing, snapshot encoding, cleanup I/O, and bookmark resolution off the main actor.
- Bound every queue, cache, result set, and repeating schedule. Publish scan progress no faster than 10 Hz.
- Cancel stale asynchronous work when selection, scope, filter, or scan state changes, and prefer direct async awaiting or event-driven observation over polling loops.
- Do not hash, preview, or load file contents during ordinary scanning.
- Stream file contents and check cancellation between chunks.
- Count hard-link allocated storage once. Document the limits of public APFS clone accounting.
- Use `OSSignposter` and Instruments for hot-path decisions. Performance claims need measured evidence.
- Keep DerivedData outside the repository.

## Working rules

- Inspect `git status --short` and relevant diffs before editing.
- Search with `rg`.
- Preserve user changes and use `apply_patch` for intentional edits.
- Keep Swift 6 strict concurrency clean. Avoid detached lifetime leaks, `@unchecked Sendable`, or actor escapes.
- Add deterministic regression coverage for behavior changes.
- Update README, architecture, release notes, security, and operator docs with product or boundary changes.
- Before every commit, verify `gh api user --jq .login` is exactly `dbuskariol`. Use repository-local author `Daniel Buskariol <32349796+dbuskariol@users.noreply.github.com>`.
- Commit small coherent changes; do not push, create a remote, publish, tag, notarize, or rotate credentials without explicit authorization.

## Verification

The repository gate is:

```sh
Scripts/verify-ci.sh
```

For focused work:

```sh
swift test
xcodebuild \
  -project Relief.xcodeproj \
  -scheme Relief \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Relief/Focused" \
  test
```

For user-visible work, launch the actual built app and exercise pointer, keyboard, loading, empty, error, cancellation, resize, menu, and alternate workspace states with Computer Use. Do not substitute source inspection for UI acceptance.

