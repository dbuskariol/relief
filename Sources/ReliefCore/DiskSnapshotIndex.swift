import Foundation
import os
import SQLite3

public actor DiskSnapshotIndex {
    private struct Header: Codable {
        var id: UUID
        var rootPath: String
        var volumeName: String?
        var startedAt: Date
        var finishedAt: Date
        var options: ScanOptions
        var issues: [ScanIssue]
        var entryCount: Int
        var summary: ScanSummary
        var overview: ScanOverview

        init(snapshot: ScanSnapshot, overview: ScanOverview) {
            id = snapshot.id
            rootPath = snapshot.rootPath
            volumeName = snapshot.volumeName
            startedAt = snapshot.startedAt
            finishedAt = snapshot.finishedAt
            options = snapshot.options
            issues = snapshot.issues
            entryCount = snapshot.entries.count
            summary = snapshot.summary()
            self.overview = overview
        }

        func metadata(storageBytes: Int64) -> ScanMetadata {
            var persistedSummary = summary
            persistedSummary.storageBytes = storageBytes
            return ScanMetadata(
                id: id,
                rootPath: rootPath,
                volumeName: volumeName,
                startedAt: startedAt,
                finishedAt: finishedAt,
                options: options,
                issues: issues,
                entryCount: entryCount,
                summary: persistedSummary
            )
        }
    }

    private static let schemaVersion = 2
    private static let sqliteTransient = unsafeBitCast(
        -1,
        to: sqlite3_destructor_type.self
    )
    private static let entryColumns = """
        entry_id, path, name, flags, logical_size, allocated_size,
        descendant_count, modified_at, created_at, category
        """
    private static let prefixedEntryColumns = """
        e.entry_id, e.path, e.name, e.flags, e.logical_size,
        e.allocated_size, e.descendant_count, e.modified_at,
        e.created_at, e.category
        """
    private static let subtreeCTE = """
        WITH RECURSIVE subtree(row_id) AS (
            SELECT row_id FROM entries
            WHERE path = ? AND (flags & 1) != 0
            UNION ALL
            SELECT child.row_id
            FROM entries AS child
            JOIN subtree AS parent ON child.parent_id = parent.row_id
        )
        """

    private static let queryQueue = DispatchQueue(
        label: "com.relief.mac.snapshot-query",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let url: URL
    private var readDatabase: SQLiteDatabase?
    private var cachedHeader: Header?

    public init(url: URL) {
        self.url = url
    }

    public func metadata() throws -> ScanMetadata {
        try header().metadata(storageBytes: fileSize())
    }

    public func overview() throws -> ScanOverview {
        try header().overview
    }

    public func directory(at path: String) throws -> FileEntry? {
        let standardized = FilePath.standardized(path)
        let statement = try reader().prepare(
            """
            SELECT \(Self.entryColumns)
            FROM entries
            WHERE path = ? AND (flags & 1) != 0
            LIMIT 1
            """
        )
        try statement.bindText(standardized, at: 1)
        guard try statement.stepRow() else { return nil }
        return try Self.readEntry(from: statement)
    }

    public func children(of path: String) throws -> [FileEntry] {
        let standardized = FilePath.standardized(path)
        let database = try reader()
        let parent = try database.prepare(
            "SELECT row_id FROM entries WHERE path = ? AND (flags & 1) != 0 LIMIT 1"
        )
        try parent.bindText(standardized, at: 1)
        guard try parent.stepRow() else { return [] }
        let parentID = parent.int64(at: 0)

        let statement = try database.prepare(
            """
            SELECT \(Self.entryColumns)
            FROM entries
            WHERE parent_id = ? AND row_id != ?
            ORDER BY allocated_size DESC, name COLLATE NOCASE, path
            """
        )
        try statement.bindInt64(parentID, at: 1)
        try statement.bindInt64(parentID, at: 2)
        return try Self.readEntries(from: statement)
    }

    public nonisolated func search(
        _ query: String,
        scopePath: String,
        minimumSize: Int64 = 0,
        category: FileCategory? = nil,
        activityPeriod: FileActivityPeriod? = nil,
        now: Date = .now,
        limit: Int = 5_000
    ) async throws -> [FileEntry] {
        guard limit > 0 else { return [] }
        let standardizedScope = FilePath.standardized(scopePath)
        return try await withInterruptibleDatabase { database in
            var clauses = ["e.path != ?", "e.allocated_size >= ?"]
            var binders: [(SQLiteStatement, Int32) throws -> Void] = [
                { try $0.bindText(standardizedScope, at: $1) },
                { try $0.bindInt64(minimumSize, at: $1) },
            ]
            if let trimmed = query.nilIfBlank {
                for term in trimmed.split(whereSeparator: \.isWhitespace) {
                    clauses.append("e.path LIKE ? ESCAPE '\\' COLLATE NOCASE")
                    let pattern = "%\(Self.escapeLike(String(term)))%"
                    binders.append { try $0.bindText(pattern, at: $1) }
                }
            }
            if let category,
               let categoryNumber = FileCategory.allCases.firstIndex(of: category) {
                clauses.append("e.category = ?")
                binders.append { try $0.bindInt64(Int64(categoryNumber), at: $1) }
            }
            if let activityPeriod {
                let (activityClauses, values) = Self.activityClauses(for: activityPeriod, now: now)
                clauses.append(contentsOf: activityClauses)
                for value in values {
                    binders.append { try $0.bindDouble(value, at: $1) }
                }
            }
            let statement = try database.prepare(
                """
                \(Self.subtreeCTE)
                SELECT \(Self.prefixedEntryColumns)
                FROM entries AS e
                JOIN subtree ON subtree.row_id = e.row_id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY e.allocated_size DESC, e.name COLLATE NOCASE, e.path
                LIMIT ?
                """
            )
            try statement.bindText(standardizedScope, at: 1)
            var index: Int32 = 2
            for binder in binders {
                try binder(statement, index)
                index += 1
            }
            try statement.bindInt64(Int64(limit), at: index)
            return try Self.readEntries(from: statement)
        }
    }

    public nonisolated func categorySummaries(
        under scopePath: String,
        activityPeriod: FileActivityPeriod? = nil,
        now: Date = .now
    ) async throws -> [CategorySummary] {
        let standardizedScope = FilePath.standardized(scopePath)
        return try await withInterruptibleDatabase { database in
            var clauses = ["(e.flags & 1) = 0"]
            var dateValues: [Double] = []
            if let activityPeriod {
                let (activityClauses, values) = Self.activityClauses(for: activityPeriod, now: now)
                clauses.append(contentsOf: activityClauses)
                dateValues.append(contentsOf: values)
            }
            let statement = try database.prepare(
                """
                \(Self.subtreeCTE)
                SELECT e.category, SUM(e.allocated_size), COUNT(*)
                FROM entries AS e
                JOIN subtree ON subtree.row_id = e.row_id
                WHERE \(clauses.joined(separator: " AND "))
                GROUP BY e.category
                ORDER BY SUM(e.allocated_size) DESC
                """
            )
            try statement.bindText(standardizedScope, at: 1)
            for (offset, value) in dateValues.enumerated() {
                try statement.bindDouble(value, at: Int32(offset + 2))
            }
            var values: [CategorySummary] = []
            while try statement.stepRow() {
                let categoryIndex = Int(statement.int64(at: 0))
                guard FileCategory.allCases.indices.contains(categoryIndex) else {
                    throw ReliefError.invalidSnapshot
                }
                values.append(
                    CategorySummary(
                        category: FileCategory.allCases[categoryIndex],
                        size: statement.int64(at: 1),
                        fileCount: Int(statement.int64(at: 2))
                    )
                )
            }
            return values
        }
    }

    public nonisolated func ageBuckets(
        under scopePath: String,
        category: FileCategory? = nil,
        now: Date = .now
    ) async throws -> [AgeBucket] {
        let standardizedScope = FilePath.standardized(scopePath)
        return try await withInterruptibleDatabase { database in
            let day: TimeInterval = 86_400
            let week = now.addingTimeInterval(-7 * day).timeIntervalSinceReferenceDate
            let month = now.addingTimeInterval(-30 * day).timeIntervalSinceReferenceDate
            let sixMonths = now.addingTimeInterval(-180 * day).timeIntervalSinceReferenceDate
            let year = now.addingTimeInterval(-365 * day).timeIntervalSinceReferenceDate
            let statement = try database.prepare(
                """
                \(Self.subtreeCTE)
                SELECT
                    CASE
                        WHEN COALESCE(e.modified_at, ?) >= ? THEN 0
                        WHEN COALESCE(e.modified_at, ?) >= ? THEN 1
                        WHEN COALESCE(e.modified_at, ?) >= ? THEN 2
                        WHEN COALESCE(e.modified_at, ?) >= ? THEN 3
                        ELSE 4
                    END AS period,
                    COALESCE(SUM(e.allocated_size), 0),
                    COUNT(*)
                FROM entries AS e
                JOIN subtree ON subtree.row_id = e.row_id
                WHERE (e.flags & 1) = 0
                    \(category == nil ? "" : "AND e.category = ?")
                GROUP BY period
                """
            )
            try statement.bindText(standardizedScope, at: 1)
            let referenceTime = now.timeIntervalSinceReferenceDate
            for (offset, threshold) in [week, month, sixMonths, year].enumerated() {
                let start = Int32(2 + offset * 2)
                try statement.bindDouble(referenceTime, at: start)
                try statement.bindDouble(threshold, at: start + 1)
            }
            if let category,
               let categoryIndex = FileCategory.allCases.firstIndex(of: category) {
                try statement.bindInt64(Int64(categoryIndex), at: 10)
            }
            var values = FileActivityPeriod.allCases.map {
                AgeBucket(period: $0, size: 0, fileCount: 0)
            }
            while try statement.stepRow() {
                let index = Int(statement.int64(at: 0))
                guard values.indices.contains(index) else { throw ReliefError.invalidSnapshot }
                values[index].size = statement.int64(at: 1)
                values[index].fileCount = Int(statement.int64(at: 2))
            }
            return values
        }
    }

    public nonisolated func largestFiles(
        minimumSize: Int64 = 0,
        olderThan: Date? = nil,
        limit: Int
    ) async throws -> [FileEntry] {
        guard limit > 0 else { return [] }
        return try await withInterruptibleDatabase { database in
            var sql =
                """
                SELECT \(Self.entryColumns)
                FROM entries
                WHERE (flags & 1) = 0 AND allocated_size >= ?
                """
            if olderThan != nil {
                sql += " AND modified_at < ?"
            }
            sql += " ORDER BY allocated_size DESC, name COLLATE NOCASE, path LIMIT ?"
            let statement = try database.prepare(sql)
            try statement.bindInt64(minimumSize, at: 1)
            var index: Int32 = 2
            if let olderThan {
                try statement.bindDouble(olderThan.timeIntervalSinceReferenceDate, at: index)
                index += 1
            }
            try statement.bindInt64(Int64(limit), at: index)
            return try Self.readEntries(from: statement)
        }
    }

    public nonisolated func duplicateCandidates(
        minimumSize: Int64 = 1_000_000
    ) async throws -> [FileEntry] {
        try await withInterruptibleDatabase { database in
            let statement = try database.prepare(
                """
                SELECT \(Self.prefixedEntryColumns)
                FROM entries AS e
                JOIN (
                    SELECT logical_size
                    FROM entries
                    WHERE (flags & 1) = 0 AND logical_size >= ?
                    GROUP BY logical_size
                    HAVING COUNT(*) > 1
                ) AS duplicate_sizes
                  ON duplicate_sizes.logical_size = e.logical_size
                WHERE (e.flags & 1) = 0
                ORDER BY e.logical_size DESC, e.path
                """
            )
            try statement.bindInt64(minimumSize, at: 1)
            return try Self.readEntries(from: statement)
        }
    }

    public nonisolated func cleanupCandidates(
        for rule: CleanupRule,
        now: Date = .now
    ) async throws -> [FileEntry] {
        guard rule.limits.maximumItems > 0, rule.limits.maximumBytes > 0 else {
            return []
        }
        let metadata = try await metadata()
        return try await withInterruptibleDatabase { database in
            let matcher = RuleMatcher()
            var best = FileEntryTopK(limit: rule.limits.maximumItems)
            var seen: Set<UUID> = []
            seen.reserveCapacity(rule.limits.maximumItems)

            for location in rule.roots {
                let path = FilePath.standardized(location.path)
                let rootWithinLocation = FilePath.isStandardizedDescendant(metadata.rootPath, of: path)
                guard rootWithinLocation || FilePath.isStandardizedDescendant(path, of: metadata.rootPath) else {
                    continue
                }
                let scope = rootWithinLocation ? metadata.rootPath : path
                let statement = try database.prepare(
                    """
                    \(Self.subtreeCTE)
                    SELECT \(Self.prefixedEntryColumns)
                    FROM entries AS e
                    JOIN subtree ON subtree.row_id = e.row_id
                    WHERE (e.flags & 1) = 0
                    """
                )
                try statement.bindText(scope, at: 1)
                while try statement.stepRow() {
                    let entry = try Self.readEntry(from: statement)
                    guard seen.insert(entry.id).inserted,
                          matcher.matches(entry, filter: rule.filter, now: now)
                    else {
                        continue
                    }
                    best.insert(entry)
                }
            }

            var bytes: Int64 = 0
            var result: [FileEntry] = []
            result.reserveCapacity(rule.limits.maximumItems)
            for entry in best.sortedEntries() {
                guard bytes + entry.effectiveSize <= rule.limits.maximumBytes else {
                    continue
                }
                result.append(entry)
                bytes += entry.effectiveSize
            }
            return result
        }
    }

    private nonisolated func withInterruptibleDatabase<T: Sendable>(
        _ operation: @Sendable @escaping (SQLiteDatabase) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let databaseURL = url
        let controller = InterruptController()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queryQueue.async {
                    do {
                        guard !controller.isInterrupted else {
                            throw CancellationError()
                        }
                        let database = try SQLiteDatabase(
                            url: databaseURL,
                            flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
                        )
                        try database.execute("PRAGMA query_only = ON")
                        try database.execute("PRAGMA cache_size = -16384")
                        try database.execute("PRAGMA mmap_size = 268435456")
                        guard let handle = database.rawHandle,
                              controller.attach(handle)
                        else {
                            try? database.close()
                            throw CancellationError()
                        }
                        defer {
                            controller.detach()
                            try? database.close()
                        }
                        let result = try operation(database)
                        if controller.isInterrupted {
                            throw CancellationError()
                        }
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            controller.interrupt()
        }
    }

    private func reader() throws -> SQLiteDatabase {
        if let readDatabase {
            return readDatabase
        }
        let database = try SQLiteDatabase(
            url: url,
            flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        )
        try database.execute("PRAGMA query_only = ON")
        try database.execute("PRAGMA cache_size = -32768")
        try database.execute("PRAGMA mmap_size = 268435456")
        readDatabase = database
        return database
    }

    private func header() throws -> Header {
        if let cachedHeader {
            return cachedHeader
        }
        let statement = try reader().prepare(
            "SELECT schema_version, payload FROM metadata WHERE singleton = 1"
        )
        guard try statement.stepRow(),
              statement.int64(at: 0) == Int64(Self.schemaVersion),
              let payload = statement.data(at: 1)
        else {
            throw ReliefError.invalidSnapshot
        }
        let value = try PropertyListDecoder().decode(Header.self, from: payload)
        guard value.entryCount > 0 else {
            throw ReliefError.invalidSnapshot
        }
        cachedHeader = value
        return value
    }

    private func fileSize() throws -> Int64 {
        Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    private static func readEntries(from statement: SQLiteStatement) throws -> [FileEntry] {
        var entries: [FileEntry] = []
        while try statement.stepRow() {
            entries.append(try readEntry(from: statement))
        }
        return entries
    }

    private static func readEntry(from statement: SQLiteStatement) throws -> FileEntry {
        let categoryIndex = Int(statement.int64(at: 9))
        guard let id = statement.uuid(at: 0),
              let path = statement.text(at: 1),
              let name = statement.text(at: 2),
              FileCategory.allCases.indices.contains(categoryIndex)
        else {
            throw ReliefError.invalidSnapshot
        }
        let flags = statement.int64(at: 3)
        return FileEntry(
            id: id,
            path: path,
            name: name,
            isDirectory: (flags & (1 << 0)) != 0,
            isPackage: (flags & (1 << 1)) != 0,
            isHidden: (flags & (1 << 2)) != 0,
            logicalSize: statement.int64(at: 4),
            allocatedSize: statement.int64(at: 5),
            descendantFileCount: Int(statement.int64(at: 6)),
            modifiedAt: statement.date(at: 7),
            createdAt: statement.date(at: 8),
            category: FileCategory.allCases[categoryIndex]
        )
    }

    private static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func activityClauses(
        for period: FileActivityPeriod,
        now: Date
    ) -> (clauses: [String], values: [Double]) {
        let range = dateRange(for: period, now: now)
        let referenceTime = now.timeIntervalSinceReferenceDate
        var clauses: [String] = []
        var values: [Double] = []
        if let newerThan = range.newerThan {
            clauses.append("COALESCE(e.modified_at, ?) >= ?")
            values.append(referenceTime)
            values.append(newerThan.timeIntervalSinceReferenceDate)
        }
        if let olderThan = range.olderThan {
            clauses.append("COALESCE(e.modified_at, ?) < ?")
            values.append(referenceTime)
            values.append(olderThan.timeIntervalSinceReferenceDate)
        }
        return (clauses, values)
    }

    private static func dateRange(
        for period: FileActivityPeriod,
        now: Date
    ) -> (newerThan: Date?, olderThan: Date?) {
        let day: TimeInterval = 86_400
        switch period {
        case .thisWeek:
            return (now.addingTimeInterval(-7 * day), nil)
        case .thisMonth:
            return (
                now.addingTimeInterval(-30 * day),
                now.addingTimeInterval(-7 * day)
            )
        case .oneToSixMonths:
            return (
                now.addingTimeInterval(-180 * day),
                now.addingTimeInterval(-30 * day)
            )
        case .sixToTwelveMonths:
            return (
                now.addingTimeInterval(-365 * day),
                now.addingTimeInterval(-180 * day)
            )
        case .overAYear:
            return (nil, now.addingTimeInterval(-365 * day))
        }
    }

    /// Builds an immutable, query-optimized scan index in a temporary file and
    /// atomically publishes it at `url`. The caller's snapshot remains valid;
    /// SQLite owns only bounded statement and page caches while rows stream in.
    @discardableResult
    public func build(
        from snapshot: ScanSnapshot,
        progress: (@Sendable (SnapshotSaveProgress) async -> Void)? = nil
    ) async throws -> Int64 {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        var shouldRemoveTemporary = true
        defer {
            if shouldRemoveTemporary {
                try? FileManager.default.removeItem(at: temporary)
            }
        }

        try await Self.writeDatabase(
            at: temporary,
            from: snapshot,
            progress: progress
        )

        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
        shouldRemoveTemporary = false
        return Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    private static func writeDatabase(
        at temporary: URL,
        from snapshot: ScanSnapshot,
        progress: (@Sendable (SnapshotSaveProgress) async -> Void)?
    ) async throws {
        let database = try SQLiteDatabase(
            url: temporary,
            flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        )
        try database.execute("PRAGMA page_size = 16384")
        try database.execute("PRAGMA journal_mode = OFF")
        try database.execute("PRAGMA synchronous = OFF")
        try database.execute("PRAGMA locking_mode = EXCLUSIVE")
        try database.execute("PRAGMA temp_store = FILE")
        try database.execute("PRAGMA cache_size = -65536")
        try database.execute(
            """
            CREATE TABLE metadata (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                schema_version INTEGER NOT NULL,
                payload BLOB NOT NULL
            );
            CREATE TABLE entries (
                row_id INTEGER PRIMARY KEY,
                entry_id BLOB NOT NULL,
                path TEXT NOT NULL,
                parent_id INTEGER NOT NULL,
                name TEXT NOT NULL,
                flags INTEGER NOT NULL,
                logical_size INTEGER NOT NULL,
                allocated_size INTEGER NOT NULL,
                descendant_count INTEGER NOT NULL,
                modified_at REAL,
                created_at REAL,
                category INTEGER NOT NULL
            );
            """
        )

        do {
            let insert = try database.prepare(
                """
                INSERT INTO entries(
                    row_id, entry_id, path, parent_id, name, flags, logical_size,
                    allocated_size, descendant_count, modified_at, created_at,
                    category
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """
            )
            let categoryNumbers = Dictionary(
                uniqueKeysWithValues: FileCategory.allCases.enumerated().map {
                    ($0.element, Int64($0.offset))
                }
            )
            let clock = ContinuousClock()
            let startedAt = clock.now
            var lastProgressAt = startedAt
            var directoryRowByPath: [String: Int64] = [:]
            directoryRowByPath.reserveCapacity(max(snapshot.entries.count / 8, 1))
            for (index, entry) in snapshot.entries.enumerated() where entry.isDirectory {
                directoryRowByPath[entry.path] = Int64(index + 1)
            }
            var categoryValues: [FileCategory: (size: Int64, count: Int)] = [:]
            categoryValues.reserveCapacity(FileCategory.allCases.count)
            let periods = FileActivityPeriod.allCases
            var ageValues = periods.map { AgeBucket(period: $0, size: 0, fileCount: 0) }
            var cleanup = FileEntryTopK(limit: 2_000)
            var stale = FileEntryTopK(limit: 100)
            let staleCutoff = snapshot.finishedAt.addingTimeInterval(-180 * 86_400)

            try database.execute("BEGIN IMMEDIATE")
            do {
                for (index, entry) in snapshot.entries.enumerated() {
                    if index.isMultiple(of: 4_096) {
                        try Task.checkCancellation()
                    }
                    try insert.reset()
                    try insert.bindInt64(Int64(index + 1), at: 1)
                    try insert.bindUUID(entry.id, at: 2)
                    try insert.bindText(entry.path, at: 3)
                    let parentID = entry.path == snapshot.rootPath
                        ? 0
                        : directoryRowByPath[entry.parentPath, default: 0]
                    guard entry.path == snapshot.rootPath || parentID != 0 else {
                        throw ReliefError.invalidSnapshot
                    }
                    try insert.bindInt64(parentID, at: 4)
                    try insert.bindText(entry.name, at: 5)
                    try insert.bindInt64(Self.flags(for: entry), at: 6)
                    try insert.bindInt64(entry.logicalSize, at: 7)
                    try insert.bindInt64(entry.allocatedSize, at: 8)
                    try insert.bindInt64(Int64(entry.descendantFileCount), at: 9)
                    try insert.bindDate(entry.modifiedAt, at: 10)
                    try insert.bindDate(entry.createdAt, at: 11)
                    try insert.bindInt64(categoryNumbers[entry.category, default: 0], at: 12)
                    try insert.stepDone()

                    if !entry.isDirectory {
                        let current = categoryValues[entry.category, default: (0, 0)]
                        categoryValues[entry.category] = (
                            current.size + entry.effectiveSize,
                            current.count + 1
                        )
                        let modifiedAt = entry.modifiedAt ?? snapshot.finishedAt
                        if let activityIndex = periods.firstIndex(where: {
                            $0.contains(modifiedAt, now: snapshot.finishedAt)
                        }) {
                            ageValues[activityIndex].size += entry.effectiveSize
                            ageValues[activityIndex].fileCount += 1
                        }
                        if entry.effectiveSize >= 1_000_000 {
                            cleanup.insert(entry)
                        }
                        if entry.effectiveSize >= 100_000_000,
                           (entry.modifiedAt ?? .distantFuture) < staleCutoff {
                            stale.insert(entry)
                        }
                    }

                    let now = clock.now
                    if now - lastProgressAt >= .milliseconds(100)
                        || index + 1 == snapshot.entries.count {
                        lastProgressAt = now
                        await progress?(
                            SnapshotSaveProgress(
                                writtenEntries: index + 1,
                                totalEntries: snapshot.entries.count,
                                elapsed: startedAt.duration(to: now).timeInterval
                            )
                        )
                    }
                }
                let cleanupEntries = cleanup.sortedEntries()
                let overview = ScanOverview(
                    categorySummaries: categoryValues.map { category, value in
                        CategorySummary(
                            category: category,
                            size: value.size,
                            fileCount: value.count
                        )
                    }
                    .sorted { $0.size > $1.size },
                    ageBuckets: ageValues,
                    largestFiles: Array(cleanupEntries.prefix(50)),
                    staleLargeFiles: stale.sortedEntries(),
                    cleanupEntries: cleanupEntries
                )
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                let header = try encoder.encode(Header(snapshot: snapshot, overview: overview))
                let metadata = try database.prepare(
                    "INSERT INTO metadata(singleton, schema_version, payload) VALUES(1, ?, ?)"
                )
                try metadata.bindInt64(Int64(Self.schemaVersion), at: 1)
                try metadata.bindData(header, at: 2)
                try metadata.stepDone()
                try database.execute("COMMIT")
            } catch {
                try? database.execute("ROLLBACK")
                throw error
            }
        }

        try Task.checkCancellation()
        try database.execute(
            """
            CREATE UNIQUE INDEX entries_directory_path
                ON entries(path) WHERE (flags & 1) != 0;
            CREATE INDEX entries_parent_size
                ON entries(parent_id, allocated_size DESC, name COLLATE NOCASE);
            PRAGMA optimize;
            """
        )
        try database.close()
    }

    private static func flags(for entry: FileEntry) -> Int64 {
        var value: Int64 = 0
        if entry.isDirectory { value |= 1 << 0 }
        if entry.isPackage { value |= 1 << 1 }
        if entry.isHidden { value |= 1 << 2 }
        return value
    }

    private final class InterruptController: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (handle: UInt(0), interrupted: false))

        var isInterrupted: Bool {
            state.withLock(\.interrupted)
        }

        func attach(_ handle: OpaquePointer) -> Bool {
            let address = UInt(bitPattern: handle)
            return state.withLock { current in
                guard !current.interrupted else { return false }
                current.handle = address
                return true
            }
        }

        func detach() {
            state.withLock { current in
                current.handle = 0
            }
        }

        func interrupt() {
            state.withLock { current in
                current.interrupted = true
                if current.handle != 0,
                   let pointer = OpaquePointer(bitPattern: current.handle) {
                    sqlite3_interrupt(pointer)
                }
            }
        }
    }

    private final class SQLiteDatabase {
        private var handle: OpaquePointer?

        var rawHandle: OpaquePointer? {
            handle
        }

        init(url: URL, flags: Int32) throws {
            var database: OpaquePointer?
            let result = sqlite3_open_v2(url.path, &database, flags, nil)
            guard result == SQLITE_OK, let database else {
                let message = database.map { String(cString: sqlite3_errmsg($0)) }
                    ?? "Unable to open the snapshot database"
                if let database {
                    sqlite3_close_v2(database)
                }
                throw SQLiteError(result: result, message: message)
            }
            handle = database
            sqlite3_extended_result_codes(database, 1)
            sqlite3_busy_timeout(database, 5_000)
        }

        deinit {
            if let handle {
                sqlite3_close_v2(handle)
            }
        }

        func execute(_ sql: String) throws {
            guard let handle else { throw SQLiteError.closed }
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
            guard result == SQLITE_OK else {
                let message = errorMessage.map { String(cString: $0) }
                    ?? String(cString: sqlite3_errmsg(handle))
                sqlite3_free(errorMessage)
                throw SQLiteError(result: result, message: message)
            }
        }

        func prepare(_ sql: String) throws -> SQLiteStatement {
            guard let handle else { throw SQLiteError.closed }
            var statement: OpaquePointer?
            let result = sqlite3_prepare_v3(
                handle,
                sql,
                -1,
                UInt32(SQLITE_PREPARE_PERSISTENT),
                &statement,
                nil
            )
            guard result == SQLITE_OK, let statement else {
                throw SQLiteError(
                    result: result,
                    message: String(cString: sqlite3_errmsg(handle))
                )
            }
            return SQLiteStatement(database: handle, statement: statement)
        }

        func close() throws {
            guard let handle else { return }
            let result = sqlite3_close_v2(handle)
            guard result == SQLITE_OK else {
                throw SQLiteError(
                    result: result,
                    message: String(cString: sqlite3_errmsg(handle))
                )
            }
            self.handle = nil
        }
    }

    private final class SQLiteStatement {
        private let database: OpaquePointer
        private let statement: OpaquePointer

        init(database: OpaquePointer, statement: OpaquePointer) {
            self.database = database
            self.statement = statement
        }

        deinit {
            sqlite3_finalize(statement)
        }

        func reset() throws {
            let result = sqlite3_reset(statement)
            guard result == SQLITE_OK else { throw error(result) }
            sqlite3_clear_bindings(statement)
        }

        func bindInt64(_ value: Int64, at index: Int32) throws {
            let result = sqlite3_bind_int64(statement, index, value)
            guard result == SQLITE_OK else { throw error(result) }
        }

        func bindDouble(_ value: Double, at index: Int32) throws {
            let result = sqlite3_bind_double(statement, index, value)
            guard result == SQLITE_OK else { throw error(result) }
        }

        func bindText(_ value: String, at index: Int32) throws {
            let result = value.withCString {
                sqlite3_bind_text(
                    statement,
                    index,
                    $0,
                    -1,
                    DiskSnapshotIndex.sqliteTransient
                )
            }
            guard result == SQLITE_OK else { throw error(result) }
        }

        func bindData(_ value: Data, at index: Int32) throws {
            let result = value.withUnsafeBytes {
                sqlite3_bind_blob(
                    statement,
                    index,
                    $0.baseAddress,
                    Int32($0.count),
                    DiskSnapshotIndex.sqliteTransient
                )
            }
            guard result == SQLITE_OK else { throw error(result) }
        }

        func bindUUID(_ value: UUID, at index: Int32) throws {
            var bytes = value.uuid
            let result = withUnsafeBytes(of: &bytes) {
                sqlite3_bind_blob(
                    statement,
                    index,
                    $0.baseAddress,
                    Int32($0.count),
                    DiskSnapshotIndex.sqliteTransient
                )
            }
            guard result == SQLITE_OK else { throw error(result) }
        }

        func bindDate(_ value: Date?, at index: Int32) throws {
            let result: Int32
            if let value {
                result = sqlite3_bind_double(
                    statement,
                    index,
                    value.timeIntervalSinceReferenceDate
                )
            } else {
                result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw error(result) }
        }

        func stepDone() throws {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return }
            if result == SQLITE_INTERRUPT { throw CancellationError() }
            throw error(result)
        }

        func stepRow() throws -> Bool {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW { return true }
            if result == SQLITE_DONE { return false }
            if result == SQLITE_INTERRUPT { throw CancellationError() }
            throw error(result)
        }

        func int64(at index: Int32) -> Int64 {
            sqlite3_column_int64(statement, index)
        }

        func text(at index: Int32) -> String? {
            guard sqlite3_column_type(statement, index) != SQLITE_NULL,
                  let pointer = sqlite3_column_text(statement, index)
            else {
                return nil
            }
            return String(cString: pointer)
        }

        func data(at index: Int32) -> Data? {
            guard sqlite3_column_type(statement, index) != SQLITE_NULL,
                  let pointer = sqlite3_column_blob(statement, index)
            else {
                return nil
            }
            return Data(
                bytes: pointer,
                count: Int(sqlite3_column_bytes(statement, index))
            )
        }

        func uuid(at index: Int32) -> UUID? {
            guard let data = data(at: index), data.count == 16 else { return nil }
            return data.withUnsafeBytes {
                let bytes = $0.bindMemory(to: UInt8.self)
                guard let baseAddress = bytes.baseAddress else { return nil }
                return NSUUID(uuidBytes: baseAddress) as UUID
            }
        }

        func date(at index: Int32) -> Date? {
            guard sqlite3_column_type(statement, index) != SQLITE_NULL else {
                return nil
            }
            return Date(
                timeIntervalSinceReferenceDate: sqlite3_column_double(statement, index)
            )
        }

        private func error(_ result: Int32) -> SQLiteError {
            SQLiteError(
                result: result,
                message: String(cString: sqlite3_errmsg(database))
            )
        }
    }
}

private struct SQLiteError: LocalizedError {
    var result: Int32
    var message: String

    static let closed = SQLiteError(
        result: SQLITE_MISUSE,
        message: "The snapshot database is closed."
    )

    var errorDescription: String? {
        "Snapshot database error \(result): \(message)"
    }
}
