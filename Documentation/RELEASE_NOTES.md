# Relief 0.1.0

## New

- Native macOS 26 disk-space dashboard with mounted-volume capacity and scan shortcuts.
- Bounded concurrent, metadata-only scans with first-class pause, resume, cancellation, and accurate active timing.
- Hard-link-aware allocated-size accounting and same-volume boundaries.
- Atomically saved scan snapshots for instant offline browsing.
- Persistent security-scoped authorization for selected scan roots.
- Full Disk Access readiness detection and a direct route to the exact macOS System Settings pane.
- Interactive treemap, file table, type breakdown, and age breakdown.
- Indexed path search, category filters, breadcrumbs, Finder reveal, file open, and metadata inspector.
- Largest-file, stale-file, storage-kind, and duplicate insights.
- Two-stage duplicate verification with quick block hashes and streamed SHA-256.
- Reviewable multi-file cleanup with changed-file detection and recoverable Trash moves.
- Granular cleanup automation filters, power policies, schedules, and run caps.
- Signed `SMAppService` LaunchAgent architecture for scheduled jobs.
- Local cleanup audit history and menu bar quick actions.
- Sparkle update integration, privacy manifest, universal Developer ID tooling, notarization, DMG, checksums, and release provenance.
- Instruments signposts for scan, duplicate, and cleanup performance work.
- A repeatable release benchmark executable for worker-count regression testing.

## Requirements

- macOS 26 or later.
- Full Disk Access is optional and only needed to scan macOS-protected locations.
