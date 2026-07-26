# Relief Architecture

## Product boundaries

Relief has three build products:

| Product | Responsibility |
| --- | --- |
| `Relief` | Native SwiftUI/AppKit application, scan orchestration, saved-scan browser, cleanup review, automation editor, settings, menu bar surface, and Sparkle updates |
| `ReliefCore` | Sendable models and filesystem, persistence, analysis, duplicate, cleanup, scheduling, bookmark, and power-policy engines |
| `ReliefAgent` | Short-lived Service Management LaunchAgent that evaluates due rules, runs bounded work, persists results, and exits |

There is no privileged helper, daemon, kernel extension, system extension, XPC service, database server, web view, or network service.

## Scan pipeline

1. A native open panel grants access to a folder or volume.
2. `FileScanner` standardizes the root and reads its volume identity.
3. `FileManager.DirectoryEnumerator` prefetches directory, regular-file, symlink, package, hidden, logical-size, allocated-size, dates, content type, resource identifier, and volume values.
4. Relief skips symbolic links, unwanted metadata folders, excluded prefixes, and other mounted volumes by default.
5. Files become compact value-type `FileEntry` records. Stable resource identifiers prevent hard links from counting allocated bytes more than once.
6. Progress is coalesced to a 100 ms cadence and delivered through an async `@Sendable` callback.
7. A bottom-up aggregation computes directory logical bytes, unique allocated bytes, and descendant file counts.
8. The completed snapshot is encoded as a binary property list and atomically replaced in Application Support.

There is no content hashing, thumbnailing, Quick Look generation, MIME sniffing, network access, or main-actor filesystem work in the scan hot path.

`OSSignposter` records scan intervals under subsystem `com.relief.mac`. Instruments is the authority for regression work; intuition is not.

## Saved scans and indexed views

`ScanSnapshot` is a flat immutable metadata index. A flat representation avoids deeply recursive decoding and keeps search cache-friendly. When a snapshot opens, Relief builds path-to-child and identifier-to-entry indexes, category and age summaries, and bounded largest/stale/cleanup lists once on a detached task. Views then read those immutable caches instead of rescanning or resorting the full entry array during SwiftUI updates:

- immediate children for treemap/list navigation;
- case- and diacritic-insensitive path search;
- category totals;
- modification-age buckets;
- largest and stale-file indexes.

Interactive search is debounced and runs away from the main actor. Each new query cancels the previous task, while unfiltered folder navigation stays effectively constant-time through the child index.

Snapshots are historical evidence, not live filesystem truth. Cleanup therefore revalidates current file type, size, and modification date immediately before a Trash move.

## Duplicate pipeline

Duplicate work is separate from scanning:

1. group readable regular files by logical size;
2. discard singleton sizes;
3. hash the first and last 64 KiB;
4. discard singleton quick hashes;
5. stream full candidate contents through SHA-256 in 1 MiB chunks;
6. report only byte-identical groups.

Every stage checks cancellation. Files are never mapped wholesale into memory.

## Cleanup trust boundary

`RuleMatcher` is a pure composition of size, age, extension, category, visibility, name, path, regex, and exclusion filters.

`CleanupEngine` applies defense in depth:

- selected-root containment after URL standardization;
- protected system-prefix denial;
- regular-files-only automation;
- modification and size revalidation;
- maximum item and byte limits;
- Trash as the only mutating action;
- per-file failure capture and partial-run status.

Saved scan data is never rewritten as proof that a cleanup occurred. The historical snapshot remains historical; the next scan reflects new filesystem state.

## Scheduling

The LaunchAgent plist lives inside the signed app at `Contents/Library/LaunchAgents` and uses bundle-relative `BundleProgram`. `SMAppService.agent(plistName:)` owns registration, authorization status, and removal. Relief does not write directly to `~/Library/LaunchAgents`.

The agent wakes at a bounded 15-minute interval. It reads atomically persisted rules, checks due time and power policy, resolves security-scoped bookmarks, evaluates each due rule, writes history, updates `lastRunAt`, and exits. Work remains serialized inside one short-lived process.

## Concurrency and ownership

- Application state is isolated to `@MainActor` in an Observation model.
- Snapshot and rule persistence are actors.
- Core values crossing isolation boundaries conform to `Sendable`.
- Each long-lived UI operation has one owned `Task` and explicit cancellation.
- Duplicate and cleanup engines do not publish high-frequency observable state.
- Filesystem callbacks contain no synchronous main-thread work.
- The background helper and app coordinate through atomic whole-file replacement; each agent invocation is single-process and short-lived.

## Persistence

`~/Library/Application Support/Relief` contains:

- `Snapshots/*.reliefscan`: binary property-list scan snapshots;
- `CleanupRules.json`: readable, atomically replaced rule definitions and bookmarks;
- `CleanupHistory.json`: bounded operational audit history.

These are replaceable local application records, not backups. User files remain in their original locations or macOS Trash.

## Privacy and updates

Relief declares no tracking and no collected data. Network activity is restricted to Sparkle’s signed update feed. Release packaging rejects an absent or placeholder product-specific EdDSA key, an unsigned feed, verification-disabled extraction, a non-universal executable, missing Hardened Runtime, debug entitlements, missing privacy manifest, invalid nested signatures, or an unstapled shipping artifact.
