# Relief

Relief is a native disk-space analyzer, saved-scan browser, and cleanup manager for macOS 26. It combines fast filesystem metadata traversal, four connected ways to explore storage, immutable SQLite scans, opt-in duplicate verification, recoverable cleanup, and tightly bounded scheduled rules in one focused Mac app.

Relief is not a generic file browser, antivirus product, cloud optimizer, or irreversible “one-click cleaner.” It shows what is consuming storage, preserves the evidence from each scan, and keeps every destructive decision explicit and recoverable through macOS Trash.

## See what is consuming space

Scan a chosen folder, volume, or the startup disk, then move through the result at any depth. Every Explore view shares the same folder, breadcrumb, search, type filter, activity filter, and native information inspector.

- Treemap sizes blocks by allocated space, labels blocks when room permits, and shows the pointed item’s name, path, type, size, file count, and share of the current folder.
- List uses a native sortable table for names, allocated size, descendant file count, kind, and modification date.
- Types groups descendant files by native content classification, then opens a navigable result table for the selected kind.
- Activity groups descendant files by modification age, then opens a navigable result table for the selected period.
- A single click opens folders in every view. Files remain selected for Info, Finder, reveal, and cleanup actions.
- The Info control opens a native trailing inspector for the selected file or current folder without displacing the navigation sidebar.
- The inspector has a stable column contract and the Explore controls keep one consistent two-row hierarchy, including during live window resizing.
- Breadcrumbs and Up preserve the active view while moving through the saved hierarchy.
- Search is scoped to the current folder and composes with type, activity, and minimum-size filters.

All directory sizes are scan-time aggregates. Relief reports both logical and filesystem-allocated size, uses the latter for disk-space visualizations, and keeps stable resource identifiers from double-counting hard-linked allocation.

## Scan quickly without hiding the work

An ordinary scan reads filesystem metadata, not file contents. `FileScanner` maintains a bounded directory queue and uses up to eight concurrent workers by default—the measured throughput knee on the development machine—rather than creating one unbounded task per directory. Each worker requests shallow directory batches with file type, size, dates, content type, resource identifier, package, hidden, and volume values prefetched by the filesystem.

The scan surface reports the current path, item count, logical size, allocated size, active elapsed time, determinate progress when the volume provides a credible capacity baseline, and an estimated time remaining after enough evidence exists. Progress updates are coalesced to 10 Hz so the interface does not compete with traversal.

Pause and resume are engine states. Pausing preserves the directory queue, completed metadata, hard-link accounting, and suspended workers; resuming continues that same scan. Cancellation releases paused workers and is checked during traversal, aggregation, and persistence.

On an 8-core Apple M2 MacBook Air, the current regression benchmark measured:

| Target | Entries | Result |
| --- | ---: | ---: |
| `/Applications` metadata traversal | 438,613 | 5.98 s |
| Startup-volume metadata traversal | 6,782,850 | 184.8 s |
| Same startup-volume SQLite snapshot build | 6,782,850 | 18.47 s |
| Saved query-store size | 6,782,850 | 1.811 GB |

The startup-volume traversal is 56% faster than the previous 418.9-second baseline on the same Mac. These measurements are regression evidence, not universal promises: storage hardware, filesystem cache state, directory shape, protected paths, and competing I/O all affect a run. Reproduce them with:

```sh
swift run -c release ReliefScanBenchmark <folder> [workers]
swift run -c release ReliefScanBenchmark --disk-index <folder>
```

## Reopen large scans without rebuilding them in memory

Completed scans stream into a normalized SQLite database in a temporary file and are atomically published only after their rows, metadata, bounded overview, and navigation indexes are complete. SQLite is Relief’s only saved-scan format.

Opening a saved scan does not decode millions of `FileEntry` values. The app retains only the current folder, bounded overview lists, and the current progressively paged result set. Folder navigation uses a partial directory-path index and a covering parent/size/name index. Search and facet queries run against the immutable scan database away from the main actor, are cancellable, and begin with 250 results. Users can request additional 250-item pages up to a 5,000-result interface safety ceiling.

Snapshots remain historical evidence. Relief never rewrites an old scan to imply that the live filesystem still matches it.

## Find useful cleanup opportunities

Insights turns the open scan into reviewable starting points:

- largest files;
- large files not modified for at least six months;
- storage totals by file kind;
- opt-in byte-identical duplicate groups.

Duplicate analysis is deliberately separate from scanning. Relief groups regular files by logical size, compares the first and last 64 KiB, and streams full SHA-256 only for candidates that still match. File contents are never mapped wholesale into memory, and no file is called a duplicate until its complete content hash matches.

Cleanup is a review workflow. Selected files are revalidated against the live filesystem immediately before Relief moves them to macOS Trash. Relief never empties Trash and never directly unlinks a cleanup candidate.

Cleanup candidates are disclosed in 100-item pages, and suggested status is indexed once per presentation update. This bounds native table construction for very large scans while preserving the complete query-backed candidate set and explicit selection workflow.

Before a move, Relief verifies that the item:

1. remains inside the explicitly approved cleanup root;
2. is not beneath a protected system prefix;
3. is still a regular file;
4. still has the scanned logical size;
5. has not materially changed modification time;
6. remains inside the run’s item and byte limits.

Failures are recorded per item, successful and partial runs remain distinguishable, and the saved scan is left untouched.

## Automate narrowly, not blindly

Cleanup rules combine explicit roots with granular filters:

- minimum and maximum size;
- minimum age;
- extension and file kind;
- name and path substrings;
- regular expressions;
- hidden-file and package policy;
- excluded path prefixes;
- maximum item and byte counts;
- battery and Low Power Mode policy;
- manual, hourly, daily, weekly, monthly, or interval schedules;
- review-only or move-to-Trash action.

`Review only` is the default. Every rule can be previewed before it is enabled. A short-lived signed `SMAppService` LaunchAgent evaluates due rules, resolves the saved security-scoped roots, performs bounded work, records history, and exits. Relief does not install a daemon, privileged helper, kernel extension, or system extension.

## Access and permissions

Relief uses two separate macOS authorization mechanisms:

| Access | Purpose |
| --- | --- |
| Selected folder or volume | A native open panel creates a persistent security-scoped bookmark so Relief can reuse that exact approved scan or cleanup root |
| Full Disk Access | Enables complete startup-volume scans of protected Mail, Messages, Safari, and application data that macOS would otherwise deny |
| Login Items | Allows macOS to launch the short-lived scheduled-cleanup agent when scheduled rules are enabled |

Full Disk Access is controlled only by macOS. Relief probes effective readiness, reports protected locations skipped by a scan, and opens the exact System Settings pane, but it cannot grant or toggle the permission itself. A folder bookmark does not bypass Full Disk Access, and Full Disk Access never replaces cleanup-root containment.

## Native Mac controls

Relief uses SwiftUI `NavigationSplitView`, native toolbars, segmented controls, tables, inspectors, menus, alerts, settings, open panels, materials, SF Symbols, keyboard focus, accessibility descriptions, and `MenuBarExtra`. The sidebar, title hierarchy, spacing, materials, permission presentation, and release workflow follow the same native design system as Reccy and Delta.

Use Command-N for a new scan, Command-Shift-P to pause or resume, Command-. to cancel, Command-, for Settings, and Command-1 through Command-4 for Dashboard, Explore, Insights, and Cleanup.

Settings controls traversal policy, the menu-bar surface, tooltips, scheduled cleanup registration, permissions, saved-data visibility, and signed updates. The menu-bar surface starts scans, reports live state, and provides pause, resume, cancel, and main-window access without duplicating the underlying workflow.

## Architecture

Relief targets macOS 26 only. There are no availability branches, alternate legacy persistence paths, pre-release migrations, or compatibility interfaces.

| Component | Responsibility |
| --- | --- |
| `Relief` | SwiftUI/AppKit app, workspaces, native inspector and table navigation, scan orchestration, settings, menu bar, and Sparkle updates |
| `ReliefCore` | Sendable models, bounded scanner, immutable SQLite snapshots, analysis, duplicate hashing, cleanup, schedules, bookmarks, power policy, and persistence |
| `ReliefAgent` | Short-lived Service Management LaunchAgent that evaluates due rules, runs bounded work, records results, and exits |
| SQLite snapshot | Query-only saved hierarchy, scan metadata, bounded overview, and indexed navigation/search source |

Application state is isolated to `@MainActor`; the scan controller, snapshot store, and each disk query store are actors; values crossing isolation boundaries are `Sendable`; and each long-running UI operation has one owned cancellable task. `OSSignposter` intervals cover scan, duplicate, and cleanup work for Instruments.

Operational records live under `~/Library/Application Support/Relief`:

- `Snapshots/*.reliefscan`: immutable SQLite saved scans;
- `ScanRoots.json`: recently approved interactive scan roots;
- `CleanupRules.json`: cleanup definitions and approved root bookmarks;
- `CleanupHistory.json`: bounded preview and run history.

These records are not backups. User files remain at their original paths or in macOS Trash.

Read [Architecture](Documentation/ARCHITECTURE.md) for the scan pipeline, query model, concurrency ownership, authorization boundary, and cleanup invariants.

## Privacy

File names, paths, metadata, hashes, scans, cleanup rules, and history stay on the Mac. Relief has no account, analytics, advertising, tracking, telemetry, or cloud scan service. The bundled privacy manifest declares no collected data. Network access is limited to the signed Sparkle update feed.

APFS clones can share physical extents that public file-level allocated-size metadata cannot attribute precisely. Relief reports the filesystem’s allocated-size values and does not invent block-sharing precision.

## Install

Relief requires macOS 26 or later.

1. Download the notarized DMG from the [latest release](https://github.com/dbuskariol/relief/releases/latest).
2. Open the DMG and drag Relief to Applications.
3. Open Relief from Applications.
4. For a complete startup-volume scan, use Settings → Permissions → System Settings and enable Relief in Full Disk Access.
5. Start a scan, inspect the reported access issues, and review cleanup candidates before changing files.

Public releases include a notarized DMG, an EdDSA-signed Sparkle ZIP, external release notes, `SHA256SUMS`, and a machine-readable release manifest.

## Build and verify

Requirements:

- macOS 26 or later
- Xcode 26.5 or later
- Swift 6.2 or later with complete strict-concurrency checking
- XcodeGen

```sh
swift test
Scripts/verify-ci.sh
```

`Scripts/verify-ci.sh` is the certificate-free gate. It runs the complete Swift suite, regenerates and validates the Xcode project, builds Debug and Release, and checks privacy, entitlements, bundle metadata, scripts, signing assumptions, and packaged structure. GitHub runs the same gate on native Apple-silicon and Intel macOS 26 runners.

Executable DerivedData lives under `~/Library/Developer/Xcode/DerivedData/Relief`, never inside the checkout. For a stable Apple Development or Developer ID-signed local installation:

```sh
Scripts/install-development.sh
```

macOS privacy grants are tied to app identity. An ad-hoc build is suitable for compilation and unit tests, but repeatedly replacing an installed app with a differently signed build can invalidate Full Disk Access and saved authorization behavior.

## Release trust

The release pipeline builds a universal Hardened Runtime archive, validates production entitlements and nested code, requires Developer ID signing, notarizes and staples both app and DMG, signs the Sparkle archive with the product-specific `relief-ed25519` key, verifies that key against the public key embedded in the app, checks Gatekeeper, validates the external release notes and appcast, and emits checksums plus machine-readable provenance.

See [Releasing](Documentation/RELEASING.md) for rehearsal, finalization, publication, and verification gates.

## Documentation

- [Architecture](Documentation/ARCHITECTURE.md)
- [Security and privacy](SECURITY.md)
- [Release process](Documentation/RELEASING.md)
- [Release notes](Documentation/RELEASE_NOTES.md)

## Status

Relief 0.2.0 is the current release. The native scan, pause/resume, immutable saved-scan, four-view Explore, search and facets, insights, duplicate verification, cleanup review, scheduled-rule, permissions, settings, menu-bar, signing, notarization, and Sparkle architectures are implemented. Performance figures above are measured local regression evidence; production acceptance still requires the exact signed release artifact, Gatekeeper, Sparkle, installed-app interaction, and both Apple-silicon and Intel CI gates.
