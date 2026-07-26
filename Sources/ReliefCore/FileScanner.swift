import Foundation
import os
import UniformTypeIdentifiers

public struct FileScanner: Sendable {
    private static let signposter = OSSignposter(
        subsystem: "com.relief.mac",
        category: "FilesystemScan"
    )

    private let concurrentDirectoryLimit: Int

    public init(concurrentDirectoryLimit: Int? = nil) {
        // Use one bounded reader per active CPU up to the measured APFS
        // throughput knee. Current Apple silicon is saturated by eight;
        // larger pools add scheduling and filesystem-cache contention.
        let automaticLimit = min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 8)
        self.concurrentDirectoryLimit = min(max(concurrentDirectoryLimit ?? automaticLimit, 1), 32)
    }

    public func scan(
        root inputRoot: URL,
        options: ScanOptions = ScanOptions(),
        control: ScanControl = ScanControl(),
        estimatedTotalAllocatedSize priorAllocatedSize: Int64? = nil,
        progress: (@Sendable (ScanProgress) async -> Void)? = nil
    ) async throws -> ScanSnapshot {
        let signpostID = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("Scan", id: signpostID)
        defer { Self.signposter.endInterval("Scan", interval) }
        let startedAt = Date()
        let startedInstant = ContinuousClock.now
        let root = inputRoot.standardizedFileURL
        var preparedOptions = options
        preparedOptions.excludedPathPrefixes = options.excludedPathPrefixes.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        }
        let options = preparedOptions
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ReliefError.inaccessiblePath(root.path)
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .isHiddenKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .fileResourceIdentifierKey,
            .volumeIdentifierKey,
            .isVolumeKey,
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey
        ]
        let rootValues = try root.resourceValues(forKeys: keys)
        let rootVolumeID = String(describing: rootValues.volumeIdentifier)
        let volumeUsedSize: Int64? = if rootValues.isVolume == true,
                                        let total = rootValues.volumeTotalCapacity,
                                        let available = rootValues.volumeAvailableCapacity {
            max(Int64(total) - Int64(available), 0)
        } else {
            nil
        }
        let estimatedTotalAllocatedSize = [priorAllocatedSize, volumeUsedSize]
            .compactMap { $0 }
            .first { $0 > 0 }
        var issues: [ScanIssue] = []
        var rawEntries: [FileEntry] = []
        rawEntries.reserveCapacity(64_000)
        var logicalTotal: Int64 = 0
        var allocatedTotal: Int64 = 0
        var provisionalAllocatedResourceIdentifiers: Set<Data> = []
        provisionalAllocatedResourceIdentifiers.reserveCapacity(64_000)
        var lastProgressAt = ContinuousClock.now
        let clock = ContinuousClock()

        var pendingDirectories = [root]
        var activeWorkers = 0
        try await withThrowingTaskGroup(of: DirectoryBatch.self) { group in
            func scheduleAvailableWorkers() {
                while activeWorkers < concurrentDirectoryLimit,
                      let directory = pendingDirectories.popLast() {
                    activeWorkers += 1
                    group.addTask(priority: .userInitiated) {
                        try await scanDirectory(
                            directory,
                            rootVolumeID: rootVolumeID,
                            options: options,
                            control: control
                        )
                    }
                }
            }

            scheduleAvailableWorkers()
            while let batch = try await group.next() {
                activeWorkers -= 1
                try Task.checkCancellation()
                try await control.checkpoint()
                issues.append(contentsOf: batch.issues)
                pendingDirectories.append(contentsOf: batch.childDirectories)

                for entry in batch.entries {
                    let provisionalAllocatedSize: Int64
                    if let resourceIdentifier = entry.resourceIdentifier,
                       !entry.isDirectory,
                       !provisionalAllocatedResourceIdentifiers.insert(resourceIdentifier).inserted {
                        provisionalAllocatedSize = 0
                    } else {
                        provisionalAllocatedSize = entry.allocatedSize
                    }
                    rawEntries.append(entry)
                    logicalTotal += entry.logicalSize
                    allocatedTotal += provisionalAllocatedSize
                }

                let now = clock.now
                if now - lastProgressAt >= .milliseconds(100) {
                    lastProgressAt = now
                    let elapsed = await control.activeElapsed(since: startedInstant)
                    let fraction = Self.estimatedFraction(
                        completedBytes: allocatedTotal,
                        expectedBytes: estimatedTotalAllocatedSize
                    )
                    await progress?(
                        ScanProgress(
                            currentPath: batch.directoryPath,
                            itemCount: rawEntries.count,
                            totalLogicalSize: logicalTotal,
                            totalAllocatedSize: allocatedTotal,
                            elapsed: elapsed,
                            fractionCompleted: fraction,
                            estimatedTimeRemaining: Self.estimatedTimeRemaining(
                                fraction: fraction,
                                elapsed: elapsed
                            )
                        )
                    )
                }
                scheduleAvailableWorkers()
            }
        }

        try Task.checkCancellation()
        try await control.checkpoint()
        await progress?(
            ScanProgress(
                phase: .finalizing,
                currentPath: root.path,
                itemCount: rawEntries.count,
                totalLogicalSize: logicalTotal,
                totalAllocatedSize: allocatedTotal,
                elapsed: await control.activeElapsed(since: startedInstant)
            )
        )
        Self.assignAllocatedStorageDeterministically(&rawEntries)
        let entries = try await aggregateDirectories(
            root: root,
            rootValues: rootValues,
            rawEntries: rawEntries,
            logicalTotal: logicalTotal,
            allocatedTotal: allocatedTotal,
            control: control
        )
        await progress?(
            ScanProgress(
                phase: .finalizing,
                currentPath: root.path,
                itemCount: entries.count,
                totalLogicalSize: logicalTotal,
                totalAllocatedSize: allocatedTotal,
                elapsed: await control.activeElapsed(since: startedInstant)
            )
        )
        return ScanSnapshot(
            rootPath: root.path,
            volumeName: rootValues.volumeName,
            startedAt: startedAt,
            finishedAt: Date(),
            options: options,
            entries: entries,
            issues: issues
        )
    }

    private struct DirectoryBatch: Sendable {
        var directoryPath: String
        var entries: [FileEntry]
        var childDirectories: [URL]
        var issues: [ScanIssue]
    }

    private func scanDirectory(
        _ directory: URL,
        rootVolumeID: String,
        options: ScanOptions,
        control: ScanControl
    ) async throws -> DirectoryBatch {
        try await control.checkpoint()
        var enumerationOptions: FileManager.DirectoryEnumerationOptions = []
        if !options.includeHidden {
            enumerationOptions.insert(.skipsHiddenFiles)
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .isHiddenKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .fileResourceIdentifierKey
        ]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: enumerationOptions
            )
        } catch {
            return DirectoryBatch(
                directoryPath: directory.path,
                entries: [],
                childDirectories: [],
                issues: [ScanIssue(path: directory.path, message: Self.issueMessage(for: error))]
            )
        }

        var entries: [FileEntry] = []
        var children: [URL] = []
        var issues: [ScanIssue] = []
        var fileCategoryByExtension: [String: FileCategory] = [:]
        fileCategoryByExtension.reserveCapacity(32)
        entries.reserveCapacity(urls.count)
        children.reserveCapacity(min(urls.count, 128))

        for (index, url) in urls.enumerated() {
            if index.isMultiple(of: 128) {
                try await control.checkpoint()
            }
            // Read metadata from the URL returned by `contentsOfDirectory` so
            // its prefetched resource-value cache remains available. Build the
            // stored path from the already-standardized parent to normalize
            // aliases such as /tmp -> /private/tmp without rebuilding the
            // metadata URL.
            let normalizedURL = directory.appendingPathComponent(url.lastPathComponent)
            let path = normalizedURL.path
            guard !shouldExclude(url: normalizedURL, path: path, options: options) else {
                continue
            }
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { continue }
                let isDirectory = values.isDirectory == true
                let isPackage = values.isPackage == true
                if isDirectory, options.stayOnVolume {
                    // Volume-root identity must bypass the resource cache
                    // attached by root enumeration. APFS synthetic entries
                    // such as `/.nofollow` can otherwise carry a stale false
                    // `isVolume` value even though a direct lookup is true.
                    let boundaryValues = try normalizedURL.resourceValues(
                        forKeys: [.volumeIdentifierKey, .isVolumeKey]
                    )
                    guard Self.shouldTraverse(
                        stayOnVolume: true,
                        rootVolumeID: rootVolumeID,
                        itemVolumeID: String(describing: boundaryValues.volumeIdentifier),
                        itemIsVolumeRoot: boundaryValues.isVolume == true
                    )
                    else {
                        continue
                    }
                }
                let logicalSize = isDirectory ? 0 : Int64(values.fileSize ?? 0)
                let allocatedSize = isDirectory
                    ? 0
                    : Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                let category: FileCategory
                if isDirectory {
                    category = Self.category(
                        for: normalizedURL,
                        contentType: UTType(filenameExtension: normalizedURL.pathExtension),
                        isDirectory: true,
                        isPackage: isPackage
                    )
                } else {
                    let extensionName = normalizedURL.pathExtension.lowercased()
                    if let cached = fileCategoryByExtension[extensionName] {
                        category = cached
                    } else {
                        let resolved = Self.category(
                            for: normalizedURL,
                            contentType: UTType(filenameExtension: extensionName),
                            isDirectory: false,
                            isPackage: false
                        )
                        fileCategoryByExtension[extensionName] = resolved
                        category = resolved
                    }
                }
                let entry = FileEntry(
                    path: path,
                    name: normalizedURL.lastPathComponent,
                    isDirectory: isDirectory,
                    isPackage: isPackage,
                    isHidden: values.isHidden == true,
                    logicalSize: logicalSize,
                    allocatedSize: allocatedSize,
                    descendantFileCount: isDirectory ? 0 : 1,
                    modifiedAt: values.contentModificationDate,
                    createdAt: values.creationDate,
                    category: category,
                    contentType: nil,
                    resourceIdentifier: values.fileResourceIdentifier as? Data
                )
                entries.append(entry)
                if isDirectory, options.scanPackageContents || !isPackage {
                    children.append(normalizedURL)
                }
            } catch {
                issues.append(ScanIssue(path: path, message: Self.issueMessage(for: error)))
            }
        }
        return DirectoryBatch(
            directoryPath: directory.path,
            entries: entries,
            childDirectories: children,
            issues: issues
        )
    }

    private static func issueMessage(for error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.localizedDescription) [\(nsError.domain) \(nsError.code)]"
    }

    private func shouldExclude(url: URL, path: String, options: ScanOptions) -> Bool {
        if options.excludedNames.contains(url.lastPathComponent) {
            return true
        }
        return options.excludedPathPrefixes.contains { prefix in
            path == prefix || path.hasPrefix(prefix + "/")
        }
    }

    static func shouldTraverse(
        stayOnVolume: Bool,
        rootVolumeID: String,
        itemVolumeID: String,
        itemIsVolumeRoot: Bool
    ) -> Bool {
        guard stayOnVolume else { return true }
        // APFS exposes the writable Data volume below /System/Volumes while
        // also presenting the same files through firmlinks such as /Users and
        // /Applications. Never descend into a nested volume root: doing so
        // duplicates the startup volume and every physical allocation.
        return !itemIsVolumeRoot && itemVolumeID == rootVolumeID
    }

    static func assignAllocatedStorageDeterministically(_ entries: inout [FileEntry]) {
        var canonicalIndexByResourceIdentifier: [Data: Int] = [:]
        canonicalIndexByResourceIdentifier.reserveCapacity(entries.count)

        for index in entries.indices {
            let identifier = entries[index].resourceIdentifier
            entries[index].resourceIdentifier = nil
            guard !entries[index].isDirectory, let identifier else { continue }
            guard let canonicalIndex = canonicalIndexByResourceIdentifier[identifier] else {
                canonicalIndexByResourceIdentifier[identifier] = index
                continue
            }

            if entries[index].path < entries[canonicalIndex].path {
                entries[index].allocatedSize = max(
                    entries[index].allocatedSize,
                    entries[canonicalIndex].allocatedSize
                )
                entries[canonicalIndex].allocatedSize = 0
                canonicalIndexByResourceIdentifier[identifier] = index
            } else {
                entries[index].allocatedSize = 0
            }
        }
    }

    private func aggregateDirectories(
        root: URL,
        rootValues: URLResourceValues,
        rawEntries: [FileEntry],
        logicalTotal: Int64,
        allocatedTotal: Int64,
        control: ScanControl
    ) async throws -> [FileEntry] {
        struct CategoryBytes {
            var folder: Int64 = 0
            var application: Int64 = 0
            var archive: Int64 = 0
            var audio: Int64 = 0
            var code: Int64 = 0
            var document: Int64 = 0
            var image: Int64 = 0
            var movie: Int64 = 0
            var system: Int64 = 0
            var other: Int64 = 0

            mutating func add(_ bytes: Int64, to category: FileCategory) {
                switch category {
                case .folder: folder += bytes
                case .application: application += bytes
                case .archive: archive += bytes
                case .audio: audio += bytes
                case .code: code += bytes
                case .document: document += bytes
                case .image: image += bytes
                case .movie: movie += bytes
                case .system: system += bytes
                case .other: other += bytes
                }
            }

            mutating func merge(_ other: CategoryBytes) {
                folder += other.folder
                application += other.application
                archive += other.archive
                audio += other.audio
                code += other.code
                document += other.document
                image += other.image
                movie += other.movie
                system += other.system
                self.other += other.other
            }

            func value(for category: FileCategory) -> Int64 {
                switch category {
                case .folder: folder
                case .application: application
                case .archive: archive
                case .audio: audio
                case .code: code
                case .document: document
                case .image: image
                case .movie: movie
                case .system: system
                case .other: other
                }
            }
        }

        struct Aggregate {
            var logical: Int64 = 0
            var allocated: Int64 = 0
            var files: Int = 0
            var bytesByCategory = CategoryBytes()
        }

        func dominantCategory(in aggregate: Aggregate) -> FileCategory? {
            var best: (category: FileCategory, bytes: Int64)?
            for category in FileCategory.allCases {
                let bytes = aggregate.bytesByCategory.value(for: category)
                guard bytes > 0 else { continue }
                if let current = best {
                    if bytes > current.bytes
                        || (bytes == current.bytes && category.rawValue < current.category.rawValue) {
                        best = (category, bytes)
                    }
                } else {
                    best = (category, bytes)
                }
            }
            return best?.category
        }

        var aggregateByPath: [String: Aggregate] = [:]
        var directoryIndexesByDepth: [[Int]] = []
        aggregateByPath[root.path] = Aggregate()
        for (index, entry) in rawEntries.enumerated() {
            if index.isMultiple(of: 4_096) {
                try Task.checkCancellation()
                try await control.checkpoint()
            }
            if entry.isDirectory {
                let depth = pathDepth(entry.path)
                if directoryIndexesByDepth.count <= depth {
                    directoryIndexesByDepth.append(
                        contentsOf: repeatElement([], count: depth - directoryIndexesByDepth.count + 1)
                    )
                }
                directoryIndexesByDepth[depth].append(index)
                continue
            }
            let parent = entry.parentPath
            var aggregate = aggregateByPath[parent, default: Aggregate()]
            aggregate.logical += entry.logicalSize
            aggregate.allocated += entry.allocatedSize
            aggregate.files += 1
            aggregate.bytesByCategory.add(entry.allocatedSize, to: entry.category)
            aggregateByPath[parent] = aggregate
        }

        // Fold each directory into its parent once, deepest first. This avoids
        // the old O(files × path depth) ancestor walk on very large scans.
        var foldedDirectoryCount = 0
        for indexes in directoryIndexesByDepth.reversed() {
            for directoryIndex in indexes {
                if foldedDirectoryCount.isMultiple(of: 2_048) {
                    try Task.checkCancellation()
                    try await control.checkpoint()
                }
                foldedDirectoryCount += 1
                let entry = rawEntries[directoryIndex]
                let aggregate = aggregateByPath[entry.path, default: Aggregate()]
                let parent = entry.parentPath
                guard Self.isWithinRoot(parent, rootPath: root.path) else { continue }
                var parentAggregate = aggregateByPath[parent, default: Aggregate()]
                parentAggregate.logical += aggregate.logical
                parentAggregate.allocated += aggregate.allocated
                parentAggregate.files += aggregate.files
                parentAggregate.bytesByCategory.merge(aggregate.bytesByCategory)
                aggregateByPath[parent] = parentAggregate
            }
        }

        let rootAggregate = aggregateByPath[root.path]
            ?? Aggregate(logical: logicalTotal, allocated: allocatedTotal, files: rawEntries.filter { !$0.isDirectory }.count)
        let rootEntry = FileEntry(
            path: root.path,
            name: root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent,
            isDirectory: true,
            isPackage: rootValues.isPackage == true,
            isHidden: rootValues.isHidden == true,
            logicalSize: rootAggregate.logical,
            allocatedSize: rootAggregate.allocated,
            descendantFileCount: rootAggregate.files,
            modifiedAt: rootValues.contentModificationDate,
            createdAt: rootValues.creationDate,
            category: rootValues.isPackage == true
                ? Self.category(
                    for: root,
                    contentType: UTType(filenameExtension: root.pathExtension),
                    isDirectory: true,
                    isPackage: true
                )
                : dominantCategory(in: rootAggregate) ?? .folder,
            contentType: nil,
            resourceIdentifier: nil
        )

        var updated: [FileEntry] = []
        updated.reserveCapacity(rawEntries.count)
        for (index, entry) in rawEntries.enumerated() {
            if index.isMultiple(of: 4_096) {
                try Task.checkCancellation()
                try await control.checkpoint()
            }
            guard entry.isDirectory, let aggregate = aggregateByPath[entry.path] else {
                updated.append(entry)
                continue
            }
            var result = entry
            result.logicalSize = aggregate.logical
            result.allocatedSize = aggregate.allocated
            result.descendantFileCount = aggregate.files
            if !result.isPackage,
               let dominant = dominantCategory(in: aggregate) {
                result.category = dominant
            }
            updated.append(result)
        }
        return [rootEntry] + updated
    }

    private func pathDepth(_ path: String) -> Int {
        path.utf8.reduce(into: 0) { count, byte in
            if byte == 47 {
                count += 1
            }
        }
    }

    static func isWithinRoot(_ path: String, rootPath: String) -> Bool {
        if rootPath == "/" {
            return path.hasPrefix("/")
        }
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private static func estimatedFraction(
        completedBytes: Int64,
        expectedBytes: Int64?
    ) -> Double? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        // The volume-used denominator can include protected metadata,
        // snapshots, and explicitly excluded paths. Keep mapping below 100%
        // until traversal actually completes.
        return min(max(Double(completedBytes) / Double(expectedBytes), 0), 0.99)
    }

    private static func estimatedTimeRemaining(
        fraction: Double?,
        elapsed: TimeInterval
    ) -> TimeInterval? {
        guard let fraction, fraction >= 0.01, fraction < 1, elapsed >= 2 else {
            return nil
        }
        return elapsed * (1 - fraction) / fraction
    }

    public static func category(
        for url: URL,
        contentType: UTType?,
        isDirectory: Bool,
        isPackage: Bool
    ) -> FileCategory {
        if isPackage, contentType?.conforms(to: .application) == true {
            return .application
        }
        if isDirectory {
            return .folder
        }
        if let contentType {
            if contentType.conforms(to: .image) { return .image }
            if contentType.conforms(to: .movie) { return .movie }
            if contentType.conforms(to: .audio) { return .audio }
            if contentType.conforms(to: .archive) { return .archive }
            if contentType.conforms(to: .sourceCode) { return .code }
            if contentType.conforms(to: .application) { return .application }
            if contentType.conforms(to: .text) || contentType.conforms(to: .pdf) || contentType.conforms(to: .spreadsheet) {
                return .document
            }
        }

        let extensionName = url.pathExtension.lowercased()
        if ["zip", "dmg", "pkg", "xip", "tar", "gz", "bz2", "7z", "rar"].contains(extensionName) {
            return .archive
        }
        if ["swift", "m", "mm", "h", "c", "cpp", "js", "ts", "tsx", "jsx", "py", "rs", "go", "java", "kt", "json", "yaml", "yml"].contains(extensionName) {
            return .code
        }
        let path = url.path
        if path.hasPrefix("/System/") || path.hasPrefix("/Library/") {
            return .system
        }
        return .other
    }
}
