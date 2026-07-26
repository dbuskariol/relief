import Foundation

public struct ScanAnalyzer: Sendable {
    public init() {}

    public func children(of path: String, in snapshot: ScanSnapshot) -> [FileEntry] {
        snapshot.entries
            .filter { $0.parentPath == path && $0.path != path }
            .sorted(by: Self.sizeThenName)
    }

    public func search(
        _ query: String,
        in snapshot: ScanSnapshot,
        minimumSize: Int64 = 0,
        category: FileCategory? = nil,
        activityPeriod: FileActivityPeriod? = nil,
        scopePath: String? = nil,
        now: Date = .now,
        limit: Int = 5_000
    ) -> [FileEntry] {
        let terms = query
            .split(whereSeparator: \.isWhitespace)
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
        guard limit > 0 else { return [] }
        let trimThreshold = limit <= Int.max / 2 ? limit * 2 : Int.max
        var matches: [FileEntry] = []
        matches.reserveCapacity(min(trimThreshold, snapshot.entries.count))
        for entry in snapshot.entries {
            guard Self.isEntry(entry, inside: scopePath) else { continue }
            guard entry.path != scopePath else { continue }
            guard entry.effectiveSize >= minimumSize else { continue }
            guard category == nil || entry.category == category else { continue }
            if let activityPeriod,
               !activityPeriod.contains(entry.modifiedAt ?? snapshot.finishedAt, now: now) {
                continue
            }
            if !terms.isEmpty {
                let haystack = entry.path.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
                guard terms.allSatisfy(haystack.contains) else { continue }
            }
            matches.append(entry)

            // Keep memory bounded while retaining the deterministically best
            // results. This avoids sorting every match in multi-million-entry
            // scans when the UI can display only a bounded result set.
            if matches.count == trimThreshold {
                matches.sort(by: Self.sizeThenName)
                matches.removeSubrange(limit...)
            }
        }
        matches.sort(by: Self.sizeThenName)
        if matches.count > limit {
            matches.removeSubrange(limit...)
        }
        return matches
    }

    public func categorySummaries(
        in snapshot: ScanSnapshot,
        under scopePath: String? = nil
    ) -> [CategorySummary] {
        var values: [FileCategory: (size: Int64, count: Int)] = [:]
        for entry in snapshot.entries where !entry.isDirectory && Self.isEntry(entry, inside: scopePath) {
            let existing = values[entry.category, default: (0, 0)]
            values[entry.category] = (existing.size + entry.effectiveSize, existing.count + 1)
        }
        return values.map { category, value in
            CategorySummary(category: category, size: value.size, fileCount: value.count)
        }
        .sorted { $0.size > $1.size }
    }

    public func ageBuckets(
        in snapshot: ScanSnapshot,
        under scopePath: String? = nil,
        now: Date = .now
    ) -> [AgeBucket] {
        let periods = FileActivityPeriod.allCases
        var values = periods.map { AgeBucket(period: $0, size: 0, fileCount: 0) }
        for entry in snapshot.entries where !entry.isDirectory && Self.isEntry(entry, inside: scopePath) {
            let modifiedAt = entry.modifiedAt ?? snapshot.finishedAt
            guard let index = periods.firstIndex(where: { $0.contains(modifiedAt, now: now) }) else {
                continue
            }
            values[index].size += entry.effectiveSize
            values[index].fileCount += 1
        }
        return values
    }

    public func largestFiles(in snapshot: ScanSnapshot, limit: Int = 100) -> [FileEntry] {
        Array(snapshot.entries.lazy.filter { !$0.isDirectory }.sorted(by: Self.sizeThenName).prefix(limit))
    }

    public func staleFiles(
        in snapshot: ScanSnapshot,
        olderThanDays days: Int,
        minimumSize: Int64 = 0,
        now: Date = .now,
        limit: Int = 1_000
    ) -> [FileEntry] {
        let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
        return Array(
            snapshot.entries.lazy
                .filter { !$0.isDirectory && $0.effectiveSize >= minimumSize && ($0.modifiedAt ?? .distantFuture) < cutoff }
                .sorted(by: Self.sizeThenName)
                .prefix(limit)
        )
    }

    private static func sizeThenName(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
        if lhs.effectiveSize != rhs.effectiveSize {
            return lhs.effectiveSize > rhs.effectiveSize
        }
        let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.path < rhs.path
    }

    private static func isEntry(_ entry: FileEntry, inside scopePath: String?) -> Bool {
        guard let scopePath else { return true }
        return entry.isDescendantOfStandardizedPath(scopePath)
    }
}
