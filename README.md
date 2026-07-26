# Relief

Relief is a native disk-space analyzer and cleanup manager for macOS 26 and later. It combines the visual immediacy of a treemap with saved scans, indexed search, duplicate verification, reviewable cleanup, and tightly bounded scheduled rules.

Relief is local-first. File names, paths, metadata, hashes, scans, cleanup rules, and history stay on the Mac. The app has no account, analytics, advertising, telemetry, or cloud scan service.

## What Relief 0.1 does

| Area | Capability |
| --- | --- |
| Scan | Metadata-only recursive scans, same-volume boundaries, cancellation, package/hidden-file controls, inaccessible-path reporting, hard-link-aware allocated sizes, and live progress |
| Saved scans | Atomically written binary snapshots that remain browsable when a disk is disconnected |
| Explore | Interactive treemap drill-down, sortable file table, type breakdown, age breakdown, breadcrumbs, search, filters, Finder reveal, and an inspector |
| Insights | Largest files, stale large files, storage by kind, and opt-in byte-identical duplicate analysis |
| Duplicates | Size grouping, first/last-block quick hashes, then full SHA-256 only for remaining candidates |
| Cleanup | Multi-select review, metadata revalidation, protected-path checks, bounded runs, and recoverable moves to macOS Trash |
| Automations | Root bookmarks, age/size/extension/kind/name/path/regex filters, item and byte caps, power policies, manual/hourly/daily/weekly/monthly/interval schedules, preview-only or Trash actions |
| Background work | A short-lived signed `SMAppService` LaunchAgent evaluates due rules and exits |
| History | Local audit trail for previews, partial runs, failures, processed counts, and reclaimed bytes |
| Distribution | Universal Developer ID archive, Hardened Runtime, notarized app and DMG, Sparkle EdDSA updates, checksums, provenance manifest, and fail-closed release scripts |

## Performance design

Ordinary scanning never reads file contents. Relief asks the filesystem for a prefetched set of resource values in one enumeration, publishes UI progress at no more than 10 Hz, aggregates directory totals in memory, and writes a compact binary property list only after a scan completes. It deduplicates allocated size for hard links by stable file resource identifier.

Expensive work is explicit:

- duplicate hashing runs only when requested;
- quick hashes eliminate most same-size candidates before full SHA-256;
- file reads are streamed in 1 MiB chunks;
- folder navigation, breakdowns, and cleanup suggestions use precomputed immutable caches;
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

Scheduled rules use persistent security-scoped bookmarks for their selected roots. `Review only` is the default action.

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

The product-specific Sparkle EdDSA public key in `Packaging/Relief.app.plist` must be replaced before a Developer ID release can pass. Release validation intentionally rejects the placeholder.

## Project map

- `Sources/ReliefCore`: models, scan engine, saved snapshots, analysis, hashing, cleanup, scheduling, bookmarks, power policy, and persistence
- `Sources/Relief`: SwiftUI/AppKit application, workspaces, menu bar surface, settings, and updater
- `Sources/ReliefAgent`: short-lived scheduled-rule runner
- `Tests/ReliefCoreTests`: deterministic engine and safety coverage
- `Packaging`: bundle metadata, entitlements, and embedded LaunchAgent declaration
- `Scripts`: development, CI, Developer ID, notarization, DMG, Sparkle, and provenance tooling
- `Documentation`: architecture, release notes, and release operator guide

See [Architecture](Documentation/ARCHITECTURE.md), [Security](SECURITY.md), and [Releasing](Documentation/RELEASING.md).
