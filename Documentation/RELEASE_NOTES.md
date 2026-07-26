# Relief 0.2.0

## Improved

- Replaced the embedded Explore split view with the native macOS inspector so opening Info no longer shifts or clips the sidebar, title, toolbar, search field, or right edge.
- Made Treemap and List folder navigation single-click; Type and Activity result tables use the same activation contract at every depth.
- Added one consistent Info control immediately before the Type filter. It follows the selected file or current folder in Treemap, List, Types, and Activity.
- Added an indexed current-folder lookup so inspector details do not require retaining or searching the full saved scan.
- Added adaptive Explore toolbar ranges, a compact two-row arrangement, responsive shared headers, and a resizable automation editor for the minimum supported window size.
- Stabilized the Explore split-view sizing contract so live window resizing cannot re-enter AppKit constraint updates while the native inspector is open.
- Made Settings read the shipping bundle version instead of displaying a stale hard-coded value.
- Rewrote the README around the current Reccy/Delta documentation standard with exact feature, safety, architecture, permission, privacy, benchmark, build, and release details.
- Replaced retained multi-million-entry Swift indexes with immutable, disk-backed SQLite query stores.
- Reduced startup-volume traversal from the 418.9-second benchmark to 184.8 seconds on the development Mac.
- Reduced saved-scan construction to 18.47 seconds for 6,782,850 entries.
- Removed every pre-release archive reader, migration, and in-memory query fallback; SQLite is the only saved-scan contract.
- Made saved-scan reopening lazy: only metadata, the current folder, and bounded overview data enter memory.
- Made search, file-type facets, activity facets, duplicate preparation, and cleanup-rule previews query-driven and cancellation-aware.
- Added progressive 250-item result pages so large matches remain responsive and accessible.
- Added progressive 100-item cleanup-table disclosure and constant-time suggestion lookup so scans with thousands of candidates do not construct or repeatedly analyze every native row at once.
- Fixed startup-volume aggregation, nested APFS volume boundaries, synthetic aliases, directory totals, and protected-location reporting.
- Made Treemap, List, Types, and Activity consistently navigable with shared breadcrumbs, filters, tooltips, and inspector details.
- Added determinate scan/save progress, percentages, and estimated time remaining.
- Preserved scan traversal and finalization state across first-class pause and resume.
- Kept the native Reccy/Delta navigation split-view, toolbar, materials, spacing, Settings, permissions, and release design language.

## Requirements

- macOS 26 or later.
- Full Disk Access is optional and only needed to scan macOS-protected locations.
