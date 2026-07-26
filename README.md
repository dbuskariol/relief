# Relief

Relief is a native disk-space analyzer and cleanup manager for macOS 26 and later. It combines the visual immediacy of a treemap with saved scans, indexed search, duplicate verification, reviewable cleanup, and tightly bounded scheduled rules.

Relief is local-first. File names, paths, metadata, hashes, scans, cleanup rules, and history stay on the Mac. The app has no account, analytics, advertising, telemetry, or cloud scan service.

## What Relief 0.1 does

| Area | Capability |
| --- | --- |
| Scan | Bounded concurrent metadata scans, first-class pause/resume/cancel, same-volume boundaries, package/hidden-file controls, inaccessible-path reporting, hard-link-aware allocated sizes, and live progress |
| Saved scans | Immutable, atomically published SQLite snapshots with instant lazy navigation and one-time migration from Relief 0.1.0 |
| Access | Full Disk Access readiness, a direct System Settings route, and persistent security-scoped authorization for user-selected scan roots |
| Explore | Interactive treemap drill-down, sortable file table, type breakdown, age breakdown, breadcrumbs, search, filters, Finder reveal, and an inspector |
| Insights | Largest files, stale large files, storage by kind, and opt-in byte-identical duplicate analysis |
| Duplicates | Size grouping, first/last-block quick hashes, then full SHA-256 only for remaining candidates |
| Cleanup | Multi-select review, metadata revalidation, protected-path checks, bounded runs, and recoverable moves to macOS Trash |
| Automations | Root bookmarks, age/size/extension/kind/name/path/regex filters, item and byte caps, power policies, manual/hourly/daily/weekly/monthly/interval schedules, preview-only or Trash actions |
| Background work | A short-lived signed `SMAppService` LaunchAgent evaluates due rules and exits |
| History | Local audit trail for previews, partial runs, failures, processed counts, and reclaimed bytes |
| Distribution | Universal Developer ID archive, Hardened Runtime, notarized app and DMG, Sparkle EdDSA updates, checksums, provenance manifest, and fail-closed release scripts |

## Performance design

Ordinary scanning never reads file contents. Relief keeps a bounded pool of at most eight directory workers, asks the filesystem for prefetched resource values in shallow batches, caches extension-to-type classification per directory, and folds metadata bottom-up in linear time. The bound prevents task explosion and excessive disk seeking while still saturating the measured APFS throughput knee. Progress is published at no more than 10 Hz. Stable native file resource identifiers prevent hard links from counting allocated bytes more than once.

Completed scans are streamed into an embedded, immutable SQLite query store in a temporary file and atomically published only after the rows, metadata, bounded overview, and covering navigation indexes are durable. Saved scans never recreate the multi-million-entry Swift object graph: the app retains only the current directory, at most 250 initial filtered results, and bounded overview lists. Search is debounced, cancellable, and progressively paged up to a 5,000-result safety ceiling. Existing 0.1.0 archives are converted once on first open.

Pause is a cooperative engine state, not a restart. It preserves the traversal queue, completed metadata, and suspended workers. Resume continues the same scan; cancellation releases every paused worker and is also checked during aggregation and persistence handoff. Paused time is excluded from the active elapsed metric.

On an 8-core Apple M2 MacBook Air, the current release benchmark measured:

| Target | Entries | Result |
| --- | ---: | ---: |
| `/Applications` metadata traversal | 438,613 | 5.98 s |
| Startup volume metadata traversal | 6,782,850 | 184.8 s |
| Same startup-volume SQLite snapshot build | 6,782,850 | 18.47 s |
| Saved query-store size | 6,782,850 | 1.811 GB |

The startup-volume traversal is 56% faster than the prior 418.9-second benchmark on the same Mac. The 1.811 GB query store is slightly smaller than the former 1.828 GB streamed archive while replacing its separate load and Explore-index phases. Run the repeatable harness with `swift run -c release ReliefScanBenchmark <folder> [workers]`, `--snapshot`, or `--disk-index`. Results depend on filesystem cache state, storage, directory shape, and competing I/O, so these are engineering regression signals rather than universal speed claims.

Expensive work is explicit:

- duplicate hashing runs only when requested;
- quick hashes eliminate most same-size candidates before full SHA-256;
- file reads are streamed in 1 MiB chunks;
- folder navigation uses a covering parent/size index and materializes one level on demand;
- category, age, duplicate, cleanup, and search work runs against the local snapshot database;
- broad filtered results are progressively paged to keep SwiftUI and accessibility responsive;
- debounced search runs away from the main actor and cancels superseded queries;
- scan, duplicate, load, search, and preview tasks own cancellation;
- `OSSignposter` intervals cover scan, hash, and cleanup work for Instruments.

APFS clones can share physical extents that public file-level allocated-size metadata cannot attribute precisely. Relief reports the filesystem’s allocated-size values and does not invent block-sharing precision.

## Safety model

Relief never empties Trash and never directly unlinks cleanup candidates.

Before moving a file, Relief verifies that:

1. it is inside an explicitly approved rule root;
2. it is not under a protected system prefix;
3. it is still a regular file;
4. its logical size still matches the scan;
5. its modification time has not materially changed;
6. the run remains under its item and byte caps.

Interactive scan roots and scheduled rules use persistent security-scoped bookmarks created only after an explicit native open-panel selection. Full Disk Access is a separate macOS privacy grant: Relief detects effective readiness with a protected-directory probe and opens the exact System Settings pane, but it cannot grant or toggle that permission itself. `Review only` is the default automation action.

## Build and test

Requirements:

- macOS 26 or later
- Xcode 26.5 or later
- Swift 6.2 or later
- XcodeGen

```sh
swift test
Scripts/verify-ci.sh
```

Generated build products and test hosts live outside the repository under `~/Library/Developer/Xcode/DerivedData/Relief`.

For an Apple Development-signed local installation:

```sh
Scripts/install-development.sh
```

Relief uses the product-specific `relief-ed25519` Sparkle Keychain account. Release validation proves that its private signing key matches the public key embedded in `Packaging/Relief.app.plist` before it can generate or publish an update feed.

## Project map

- `Sources/ReliefCore`: models, scan engine, saved snapshots, analysis, hashing, cleanup, scheduling, bookmarks, power policy, and persistence
- `Sources/Relief`: SwiftUI/AppKit application, workspaces, menu bar surface, settings, and updater
- `Sources/ReliefAgent`: short-lived scheduled-rule runner
- `Tests/ReliefCoreTests`: deterministic engine and safety coverage
- `Packaging`: bundle metadata, entitlements, and embedded LaunchAgent declaration
- `Scripts`: development, CI, Developer ID, notarization, DMG, Sparkle, and provenance tooling
- `Documentation`: architecture, release notes, and release operator guide

See [Architecture](Documentation/ARCHITECTURE.md), [Security](SECURITY.md), and [Releasing](Documentation/RELEASING.md).
