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
        limit: Int = 5_000
    ) -> [FileEntry] {
        let terms = query
            .split(whereSeparator: \.isWhitespace)
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
        return snapshot.entries.lazy
            .filter { entry in
                guard entry.effectiveSize >= minimumSize else { return false }
                guard category == nil || entry.category == category else { return false }
                guard !terms.isEmpty else { return true }
                let haystack = entry.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                return terms.allSatisfy(haystack.contains)
            }
            .prefix(limit)
            .sorted(by: Self.sizeThenName)
    }

    public func categorySummaries(in snapshot: ScanSnapshot) -> [CategorySummary] {
        var values: [FileCategory: (size: Int64, count: Int)] = [:]
        for entry in snapshot.entries where !entry.isDirectory {
            let existing = values[entry.category, default: (0, 0)]
            values[entry.category] = (existing.size + entry.effectiveSize, existing.count + 1)
        }
        return values.map { category, value in
            CategorySummary(category: category, size: value.size, fileCount: value.count)
        }
        .sorted { $0.size > $1.size }
    }

    public func ageBuckets(in snapshot: ScanSnapshot, now: Date = .now) -> [AgeBucket] {
        let definitions: [(String, ClosedRange<TimeInterval>)] = [
            ("This week", 0...(7 * 86_400)),
            ("This month", (7 * 86_400 + 1)...(30 * 86_400)),
            ("1–6 months", (30 * 86_400 + 1)...(180 * 86_400)),
            ("6–12 months", (180 * 86_400 + 1)...(365 * 86_400)),
            ("Over a year", (365 * 86_400 + 1)...TimeInterval.greatestFiniteMagnitude)
        ]
        var values = definitions.map { AgeBucket(title: $0.0, size: 0, fileCount: 0) }
        for entry in snapshot.entries where !entry.isDirectory {
            let age = max(0, now.timeIntervalSince(entry.modifiedAt ?? snapshot.finishedAt))
            guard let index = definitions.firstIndex(where: { $0.1.contains(age) }) else { continue }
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
}

