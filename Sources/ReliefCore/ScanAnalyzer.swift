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
        let matches = snapshot.entries.lazy
            .filter { entry in
                guard Self.isEntry(entry, inside: scopePath) else { return false }
                guard entry.path != scopePath else { return false }
                guard entry.effectiveSize >= minimumSize else { return false }
                guard category == nil || entry.category == category else { return false }
                if let activityPeriod {
                    guard activityPeriod.contains(entry.modifiedAt ?? snapshot.finishedAt, now: now) else {
                        return false
                    }
                }
                guard !terms.isEmpty else { return true }
                let haystack = entry.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                return terms.allSatisfy(haystack.contains)
            }
            .sorted(by: Self.sizeThenName)
        return Array(matches.prefix(limit))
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
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private static func isEntry(_ entry: FileEntry, inside scopePath: String?) -> Bool {
        guard let scopePath else { return true }
        return entry.isDescendant(of: scopePath)
    }
}
