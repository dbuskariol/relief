import Foundation

public enum ReliefError: LocalizedError, Sendable {
    case inaccessiblePath(String)
    case invalidSnapshot
    case unsafeCleanupPath(String)
    case changedSinceScan(String)
    case missingBookmark(String)
    case snapshotRequiresRescan

    public var errorDescription: String? {
        switch self {
        case let .inaccessiblePath(path):
            "Relief cannot read \(path). Check that it exists and that Relief has access."
        case .invalidSnapshot:
            "The saved scan is incomplete or damaged."
        case let .unsafeCleanupPath(path):
            "Relief refused to clean \(path) because it is outside the approved roots or protected by its safety policy."
        case let .changedSinceScan(path):
            "\(path) changed after it was scanned. Scan again before cleaning it."
        case let .missingBookmark(path):
            "Relief no longer has access to \(path). Select the folder again."
        case .snapshotRequiresRescan:
            "This scan was saved by an earlier Relief scanner and is too large to migrate safely. Run a fresh scan to rebuild accurate totals."
        }
    }
}

public enum FileCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case folder
    case application
    case archive
    case audio
    case code
    case document
    case image
    case movie
    case system
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .folder: "Folders"
        case .application: "Applications"
        case .archive: "Archives"
        case .audio: "Audio"
        case .code: "Developer"
        case .document: "Documents"
        case .image: "Images"
        case .movie: "Movies"
        case .system: "System"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .folder: "folder.fill"
        case .application: "app.fill"
        case .archive: "archivebox.fill"
        case .audio: "waveform"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .document: "doc.fill"
        case .image: "photo.fill"
        case .movie: "film.fill"
        case .system: "gearshape.2.fill"
        case .other: "square.fill"
        }
    }
}

public struct FileEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var isPackage: Bool
    public var isHidden: Bool
    public var logicalSize: Int64
    public var allocatedSize: Int64
    public var descendantFileCount: Int
    public var modifiedAt: Date?
    public var createdAt: Date?
    public var category: FileCategory
    public var contentType: String?
    public var resourceIdentifier: Data?

    public init(
        id: UUID = UUID(),
        path: String,
        name: String? = nil,
        isDirectory: Bool = false,
        isPackage: Bool = false,
        isHidden: Bool = false,
        logicalSize: Int64 = 0,
        allocatedSize: Int64? = nil,
        descendantFileCount: Int = 0,
        modifiedAt: Date? = nil,
        createdAt: Date? = nil,
        category: FileCategory = .other,
        contentType: String? = nil,
        resourceIdentifier: Data? = nil
    ) {
        self.id = id
        self.path = path
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.logicalSize = logicalSize
        self.allocatedSize = allocatedSize ?? logicalSize
        self.descendantFileCount = descendantFileCount
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
        self.category = category
        self.contentType = contentType
        self.resourceIdentifier = resourceIdentifier
    }

    public var parentPath: String {
        guard path.count > 1 else { return path }
        var end = path.endIndex
        while end > path.startIndex {
            let previous = path.index(before: end)
            guard path[previous] == "/" else { break }
            end = previous
        }
        guard end > path.startIndex,
              let separator = path[..<end].lastIndex(of: "/")
        else {
            return "/"
        }
        if separator == path.startIndex {
            return "/"
        }
        return String(path[..<separator])
    }

    public var effectiveSize: Int64 {
        allocatedSize
    }

    public func isDescendant(of root: String) -> Bool {
        let standardizedRoot = URL(fileURLWithPath: root).standardizedFileURL.path
        let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardizedPath == standardizedRoot
            || standardizedPath.hasPrefix(standardizedRoot.hasSuffix("/") ? standardizedRoot : standardizedRoot + "/")
    }

    func isDescendantOfStandardizedPath(_ root: String) -> Bool {
        if root == "/" {
            return path.hasPrefix("/")
        }
        return path == root || path.hasPrefix(root + "/")
    }
}

public struct ScanIssue: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var path: String
    public var message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }

    public var isPermissionDenied: Bool {
        let normalized = message.lowercased()
        return normalized.contains("operation not permitted")
            || normalized.contains("permission denied")
            || normalized.contains("nscocoaerrordomain 257")
            || normalized.contains("nsposixerrordomain 1")
            || normalized.contains("nsposixerrordomain 13")
    }
}

public struct ScanOptions: Codable, Hashable, Sendable {
    public var includeHidden: Bool
    public var scanPackageContents: Bool
    public var stayOnVolume: Bool
    public var excludedNames: Set<String>
    public var excludedPathPrefixes: [String]

    public init(
        includeHidden: Bool = true,
        scanPackageContents: Bool = true,
        stayOnVolume: Bool = true,
        excludedNames: Set<String> = [".Trash", ".Trashes", ".Spotlight-V100", ".fseventsd"],
        excludedPathPrefixes: [String] = []
    ) {
        self.includeHidden = includeHidden
        self.scanPackageContents = scanPackageContents
        self.stayOnVolume = stayOnVolume
        self.excludedNames = excludedNames
        self.excludedPathPrefixes = excludedPathPrefixes
    }
}

public struct ScanProgress: Equatable, Sendable {
    public enum Phase: String, Sendable {
        case mapping
        case finalizing
        case saving
        case indexing
    }

    public var phase: Phase
    public var currentPath: String
    public var itemCount: Int
    public var totalLogicalSize: Int64
    public var totalAllocatedSize: Int64
    public var elapsed: TimeInterval
    public var fractionCompleted: Double?
    public var estimatedTimeRemaining: TimeInterval?

    public init(
        phase: Phase = .mapping,
        currentPath: String,
        itemCount: Int,
        totalLogicalSize: Int64,
        totalAllocatedSize: Int64,
        elapsed: TimeInterval,
        fractionCompleted: Double? = nil,
        estimatedTimeRemaining: TimeInterval? = nil
    ) {
        self.phase = phase
        self.currentPath = currentPath
        self.itemCount = itemCount
        self.totalLogicalSize = totalLogicalSize
        self.totalAllocatedSize = totalAllocatedSize
        self.elapsed = elapsed
        self.fractionCompleted = fractionCompleted.map { min(max($0, 0), 1) }
        self.estimatedTimeRemaining = estimatedTimeRemaining
    }
}

public struct SnapshotSaveProgress: Equatable, Sendable {
    public var writtenEntries: Int
    public var totalEntries: Int
    public var elapsed: TimeInterval

    public init(writtenEntries: Int, totalEntries: Int, elapsed: TimeInterval = 0) {
        self.writtenEntries = writtenEntries
        self.totalEntries = totalEntries
        self.elapsed = elapsed
    }

    public var fractionCompleted: Double {
        guard totalEntries > 0 else { return 1 }
        return min(max(Double(writtenEntries) / Double(totalEntries), 0), 1)
    }

    public var estimatedTimeRemaining: TimeInterval? {
        guard fractionCompleted > 0, fractionCompleted < 1, elapsed > 0 else { return nil }
        return elapsed * (1 - fractionCompleted) / fractionCompleted
    }
}

public struct SnapshotLoadProgress: Equatable, Sendable {
    public var loadedEntries: Int
    public var totalEntries: Int
    public var elapsed: TimeInterval

    public init(loadedEntries: Int, totalEntries: Int, elapsed: TimeInterval = 0) {
        self.loadedEntries = loadedEntries
        self.totalEntries = totalEntries
        self.elapsed = elapsed
    }

    public var fractionCompleted: Double {
        guard totalEntries > 0 else { return 1 }
        return min(max(Double(loadedEntries) / Double(totalEntries), 0), 1)
    }

    public var estimatedTimeRemaining: TimeInterval? {
        guard fractionCompleted > 0, fractionCompleted < 1, elapsed > 0 else { return nil }
        return elapsed * (1 - fractionCompleted) / fractionCompleted
    }
}

public struct ScanSnapshot: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var rootPath: String
    public var volumeName: String?
    public var startedAt: Date
    public var finishedAt: Date
    public var options: ScanOptions
    public var entries: [FileEntry]
    public var issues: [ScanIssue]

    public init(
        id: UUID = UUID(),
        rootPath: String,
        volumeName: String? = nil,
        startedAt: Date,
        finishedAt: Date,
        options: ScanOptions,
        entries: [FileEntry],
        issues: [ScanIssue] = []
    ) {
        self.id = id
        self.rootPath = rootPath
        self.volumeName = volumeName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.options = options
        self.entries = entries
        self.issues = issues
    }

    public var rootEntry: FileEntry? {
        entries.first { $0.path == rootPath }
    }

    public var displayName: String {
        if rootPath == "/" {
            return volumeName ?? "Startup Volume"
        }
        let name = URL(fileURLWithPath: rootPath).lastPathComponent
        return name.isEmpty ? (volumeName ?? rootPath) : name
    }

    public var totalSize: Int64 {
        rootEntry?.effectiveSize ?? entries.filter { !$0.isDirectory }.reduce(0) { $0 + $1.effectiveSize }
    }

    public var fileCount: Int {
        rootEntry?.descendantFileCount ?? entries.lazy.filter { !$0.isDirectory }.count
    }

    public var duration: TimeInterval {
        finishedAt.timeIntervalSince(startedAt)
    }

    public func summary(storageBytes: Int64 = 0) -> ScanSummary {
        ScanSummary(
            id: id,
            rootPath: rootPath,
            volumeName: volumeName,
            startedAt: startedAt,
            finishedAt: finishedAt,
            totalSize: totalSize,
            fileCount: fileCount,
            issueCount: issues.count,
            storageBytes: storageBytes
        )
    }

    public static func demo(now: Date = .now) -> ScanSnapshot {
        let root = "/Users/demo"
        let files: [FileEntry] = [
            FileEntry(path: "\(root)/Movies", isDirectory: true, logicalSize: 76_000_000_000, allocatedSize: 76_000_000_000, descendantFileCount: 3, category: .folder),
            FileEntry(path: "\(root)/Movies/Archive.mov", logicalSize: 42_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 400), category: .movie),
            FileEntry(path: "\(root)/Movies/Launch.mp4", logicalSize: 25_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 12), category: .movie),
            FileEntry(path: "\(root)/Movies/Capture.mov", logicalSize: 9_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 3), category: .movie),
            FileEntry(path: "\(root)/Developer", isDirectory: true, logicalSize: 51_000_000_000, allocatedSize: 51_000_000_000, descendantFileCount: 8_420, category: .folder),
            FileEntry(path: "\(root)/Developer/DerivedData", isDirectory: true, logicalSize: 31_000_000_000, allocatedSize: 31_000_000_000, descendantFileCount: 5_280, modifiedAt: now.addingTimeInterval(-86_400 * 5), category: .folder),
            FileEntry(path: "\(root)/Developer/node_modules", isDirectory: true, logicalSize: 20_000_000_000, allocatedSize: 20_000_000_000, descendantFileCount: 3_140, modifiedAt: now.addingTimeInterval(-86_400 * 40), category: .folder),
            FileEntry(path: "\(root)/Photos", isDirectory: true, logicalSize: 33_000_000_000, allocatedSize: 33_000_000_000, descendantFileCount: 1_240, category: .folder),
            FileEntry(path: "\(root)/Documents", isDirectory: true, logicalSize: 8_000_000_000, allocatedSize: 8_000_000_000, descendantFileCount: 620, category: .folder),
            FileEntry(path: "\(root)/Downloads", isDirectory: true, logicalSize: 17_000_000_000, allocatedSize: 17_000_000_000, descendantFileCount: 206, category: .folder),
            FileEntry(path: "\(root)/Downloads/Xcode.xip", logicalSize: 12_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 90), category: .archive),
            FileEntry(path: "\(root)/Downloads/Install.dmg", logicalSize: 5_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 65), category: .archive)
        ]
        let total = files.filter { $0.parentPath == root }.reduce(0) { $0 + $1.effectiveSize }
        let rootEntry = FileEntry(
            path: root,
            name: "Macintosh HD",
            isDirectory: true,
            logicalSize: total,
            allocatedSize: total,
            descendantFileCount: 10_489,
            category: .folder
        )
        return ScanSnapshot(
            rootPath: root,
            volumeName: "Macintosh HD",
            startedAt: now.addingTimeInterval(-4.8),
            finishedAt: now,
            options: ScanOptions(),
            entries: [rootEntry] + files
        )
    }
}

public enum SavedScanAvailability: String, Codable, Sendable {
    case ready
    case requiresRescan
}

public struct ScanMetadata: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var rootPath: String
    public var volumeName: String?
    public var startedAt: Date
    public var finishedAt: Date
    public var options: ScanOptions
    public var issues: [ScanIssue]
    public var entryCount: Int
    public var summary: ScanSummary

    public init(
        id: UUID,
        rootPath: String,
        volumeName: String?,
        startedAt: Date,
        finishedAt: Date,
        options: ScanOptions,
        issues: [ScanIssue],
        entryCount: Int,
        summary: ScanSummary
    ) {
        self.id = id
        self.rootPath = rootPath
        self.volumeName = volumeName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.options = options
        self.issues = issues
        self.entryCount = entryCount
        self.summary = summary
    }

    public init(snapshot: ScanSnapshot, storageBytes: Int64 = 0) {
        self.init(
            id: snapshot.id,
            rootPath: snapshot.rootPath,
            volumeName: snapshot.volumeName,
            startedAt: snapshot.startedAt,
            finishedAt: snapshot.finishedAt,
            options: snapshot.options,
            issues: snapshot.issues,
            entryCount: snapshot.entries.count,
            summary: snapshot.summary(storageBytes: storageBytes)
        )
    }

    public var displayName: String {
        if rootPath == "/" {
            return volumeName ?? "Startup Volume"
        }
        let name = URL(fileURLWithPath: rootPath).lastPathComponent
        return name.isEmpty ? (volumeName ?? rootPath) : name
    }

    public var totalSize: Int64 { summary.totalSize }
    public var fileCount: Int { summary.fileCount }
    public var duration: TimeInterval { finishedAt.timeIntervalSince(startedAt) }
}

public struct ScanSummary: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var rootPath: String
    public var volumeName: String?
    public var startedAt: Date
    public var finishedAt: Date
    public var totalSize: Int64
    public var fileCount: Int
    public var issueCount: Int
    public var storageBytes: Int64
    public var availability: SavedScanAvailability

    public init(
        id: UUID,
        rootPath: String,
        volumeName: String?,
        startedAt: Date,
        finishedAt: Date,
        totalSize: Int64,
        fileCount: Int,
        issueCount: Int,
        storageBytes: Int64,
        availability: SavedScanAvailability = .ready
    ) {
        self.id = id
        self.rootPath = rootPath
        self.volumeName = volumeName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.totalSize = totalSize
        self.fileCount = fileCount
        self.issueCount = issueCount
        self.storageBytes = storageBytes
        self.availability = availability
    }

    public var displayName: String {
        if availability == .requiresRescan {
            return "Earlier Relief scan"
        }
        if rootPath == "/" {
            return volumeName ?? "Startup Volume"
        }
        let name = URL(fileURLWithPath: rootPath).lastPathComponent
        return name.isEmpty ? (volumeName ?? rootPath) : name
    }
}

public struct CategorySummary: Codable, Identifiable, Hashable, Sendable {
    public var category: FileCategory
    public var size: Int64
    public var fileCount: Int

    public var id: FileCategory { category }

    public init(category: FileCategory, size: Int64, fileCount: Int) {
        self.category = category
        self.size = size
        self.fileCount = fileCount
    }
}

public enum FileActivityPeriod: String, Codable, CaseIterable, Identifiable, Sendable {
    case thisWeek
    case thisMonth
    case oneToSixMonths
    case sixToTwelveMonths
    case overAYear

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .thisWeek: "This week"
        case .thisMonth: "This month"
        case .oneToSixMonths: "1–6 months"
        case .sixToTwelveMonths: "6–12 months"
        case .overAYear: "Over a year"
        }
    }

    public func contains(_ date: Date, now: Date) -> Bool {
        let age = max(0, now.timeIntervalSince(date))
        let day: TimeInterval = 86_400
        switch self {
        case .thisWeek:
            return age <= 7 * day
        case .thisMonth:
            return age > 7 * day && age <= 30 * day
        case .oneToSixMonths:
            return age > 30 * day && age <= 180 * day
        case .sixToTwelveMonths:
            return age > 180 * day && age <= 365 * day
        case .overAYear:
            return age > 365 * day
        }
    }
}

public struct AgeBucket: Codable, Identifiable, Hashable, Sendable {
    public var period: FileActivityPeriod
    public var size: Int64
    public var fileCount: Int
    public var id: FileActivityPeriod { period }
    public var title: String { period.title }

    public init(period: FileActivityPeriod, size: Int64, fileCount: Int) {
        self.period = period
        self.size = size
        self.fileCount = fileCount
    }
}

public struct ScanOverview: Codable, Hashable, Sendable {
    public var categorySummaries: [CategorySummary]
    public var ageBuckets: [AgeBucket]
    public var largestFiles: [FileEntry]
    public var staleLargeFiles: [FileEntry]
    public var cleanupEntries: [FileEntry]

    public init(
        categorySummaries: [CategorySummary],
        ageBuckets: [AgeBucket],
        largestFiles: [FileEntry],
        staleLargeFiles: [FileEntry],
        cleanupEntries: [FileEntry]
    ) {
        self.categorySummaries = categorySummaries
        self.ageBuckets = ageBuckets
        self.largestFiles = largestFiles
        self.staleLargeFiles = staleLargeFiles
        self.cleanupEntries = cleanupEntries
    }

    public init(index: ScanIndex) {
        self.init(
            categorySummaries: index.categorySummaries,
            ageBuckets: index.ageBuckets,
            largestFiles: index.largestFiles,
            staleLargeFiles: index.staleLargeFiles,
            cleanupEntries: index.cleanupEntries
        )
    }

    public static let empty = ScanOverview(
        categorySummaries: [],
        ageBuckets: [],
        largestFiles: [],
        staleLargeFiles: [],
        cleanupEntries: []
    )
}

public struct DuplicateGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var size: Int64
    public var paths: [String]

    public init(id: String, size: Int64, paths: [String]) {
        self.id = id
        self.size = size
        self.paths = paths
    }

    public var reclaimableSize: Int64 {
        size * Int64(max(paths.count - 1, 0))
    }
}

public enum CleanupAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case reviewOnly
    case moveToTrash

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .reviewOnly: "Review only"
        case .moveToTrash: "Move to Trash"
        }
    }
}

public enum RuleSchedule: Codable, Hashable, Sendable {
    case manual
    case hourly(minute: Int)
    case daily(hour: Int, minute: Int)
    case weekly(weekday: Int, hour: Int, minute: Int)
    case monthly(day: Int, hour: Int, minute: Int)
    case interval(minutes: Int)

    public var displayName: String {
        switch self {
        case .manual: "Manual"
        case .hourly: "Hourly"
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case let .interval(minutes): "Every \(minutes) minutes"
        }
    }
}

public struct FileLocation: Codable, Hashable, Identifiable, Sendable {
    public var path: String
    public var bookmark: Data?
    public var id: String { path }

    public init(path: String, bookmark: Data? = nil) {
        self.path = path
        self.bookmark = bookmark
    }
}

public struct CleanupFilter: Codable, Hashable, Sendable {
    public var minimumSize: Int64?
    public var maximumSize: Int64?
    public var olderThanDays: Int?
    public var extensions: Set<String>
    public var categories: Set<FileCategory>
    public var nameContains: String?
    public var pathContains: String?
    public var regularExpression: String?
    public var includeHidden: Bool
    public var includePackages: Bool
    public var excludedPathPrefixes: [String]

    public init(
        minimumSize: Int64? = nil,
        maximumSize: Int64? = nil,
        olderThanDays: Int? = nil,
        extensions: Set<String> = [],
        categories: Set<FileCategory> = [],
        nameContains: String? = nil,
        pathContains: String? = nil,
        regularExpression: String? = nil,
        includeHidden: Bool = false,
        includePackages: Bool = false,
        excludedPathPrefixes: [String] = []
    ) {
        self.minimumSize = minimumSize
        self.maximumSize = maximumSize
        self.olderThanDays = olderThanDays
        self.extensions = extensions
        self.categories = categories
        self.nameContains = nameContains
        self.pathContains = pathContains
        self.regularExpression = regularExpression
        self.includeHidden = includeHidden
        self.includePackages = includePackages
        self.excludedPathPrefixes = excludedPathPrefixes
    }
}

public struct CleanupLimits: Codable, Hashable, Sendable {
    public var maximumItems: Int
    public var maximumBytes: Int64

    public init(maximumItems: Int = 1_000, maximumBytes: Int64 = 100_000_000_000) {
        self.maximumItems = maximumItems
        self.maximumBytes = maximumBytes
    }
}

public struct CleanupRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var roots: [FileLocation]
    public var filter: CleanupFilter
    public var action: CleanupAction
    public var schedule: RuleSchedule
    public var catchUpMissedRuns: Bool
    public var runOnBattery: Bool
    public var runInLowPowerMode: Bool
    public var limits: CleanupLimits
    public var createdAt: Date
    public var updatedAt: Date
    public var lastRunAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        roots: [FileLocation],
        filter: CleanupFilter,
        action: CleanupAction = .reviewOnly,
        schedule: RuleSchedule = .manual,
        catchUpMissedRuns: Bool = true,
        runOnBattery: Bool = false,
        runInLowPowerMode: Bool = false,
        limits: CleanupLimits = CleanupLimits(),
        createdAt: Date = .now,
        updatedAt: Date = .now,
        lastRunAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.roots = roots
        self.filter = filter
        self.action = action
        self.schedule = schedule
        self.catchUpMissedRuns = catchUpMissedRuns
        self.runOnBattery = runOnBattery
        self.runInLowPowerMode = runInLowPowerMode
        self.limits = limits
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastRunAt = lastRunAt
    }
}

public enum CleanupRunStatus: String, Codable, Sendable {
    case previewed
    case completed
    case partial
    case failed
}

public struct CleanupRun: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var ruleID: UUID?
    public var ruleName: String
    public var startedAt: Date
    public var finishedAt: Date
    public var status: CleanupRunStatus
    public var matchedItems: Int
    public var processedItems: Int
    public var reclaimedBytes: Int64
    public var messages: [String]

    public init(
        id: UUID = UUID(),
        ruleID: UUID?,
        ruleName: String,
        startedAt: Date,
        finishedAt: Date,
        status: CleanupRunStatus,
        matchedItems: Int,
        processedItems: Int,
        reclaimedBytes: Int64,
        messages: [String]
    ) {
        self.id = id
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.matchedItems = matchedItems
        self.processedItems = processedItems
        self.reclaimedBytes = reclaimedBytes
        self.messages = messages
    }
}
