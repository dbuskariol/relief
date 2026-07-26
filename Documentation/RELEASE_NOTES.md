# Relief 0.1.1

## Improved

- Replaced retained multi-million-entry Swift indexes with immutable, disk-backed SQLite query stores.
- Reduced startup-volume traversal from the 418.9-second benchmark to 184.8 seconds on the development Mac.
- Reduced saved-scan construction to 18.47 seconds for 6,782,850 entries.
- Removed every pre-release archive reader, migration, and in-memory query fallback; SQLite is the only saved-scan contract.
- Made saved-scan reopening lazy: only metadata, the current folder, and bounded overview data enter memory.
- Added automatic one-time conversion of Relief 0.1.0 saved scans.
- Made search, file-type facets, activity facets, duplicate preparation, and cleanup-rule previews query-driven and cancellation-aware.
- Added progressive 250-item result pages so large matches remain responsive and accessible.
- Fixed startup-volume aggregation, nested APFS volume boundaries, synthetic aliases, directory totals, and protected-location reporting.
- Made Treemap, List, Types, and Activity consistently navigable with shared breadcrumbs, filters, tooltips, and inspector details.
- Added determinate scan/save progress, percentages, and estimated time remaining.
- Preserved scan traversal and finalization state across first-class pause and resume.
- Kept the native Reccy/Delta navigation split-view, toolbar, materials, spacing, Settings, permissions, and release design language.

## Requirements

- macOS 26 or later.
- Full Disk Access is optional and only needed to scan macOS-protected locations.
