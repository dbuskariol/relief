import Foundation
import os
import UniformTypeIdentifiers

public struct FileScanner: Sendable {
    private static let signposter = OSSignposter(
        subsystem: "com.relief.mac",
        category: "FilesystemScan"
    )

    public init() {}

    public func scan(
        root inputRoot: URL,
        options: ScanOptions = ScanOptions(),
        progress: (@Sendable (ScanProgress) async -> Void)? = nil
    ) async throws -> ScanSnapshot {
        let signpostID = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("Scan", id: signpostID)
        defer { Self.signposter.endInterval("Scan", interval) }
        let startedAt = Date()
        let root = inputRoot.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ReliefError.inaccessiblePath(root.path)
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .isHiddenKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .contentTypeKey,
            .fileResourceIdentifierKey,
            .volumeIdentifierKey,
            .volumeNameKey
        ]
        let rootValues = try root.resourceValues(forKeys: keys)
        let rootVolumeID = String(describing: rootValues.volumeIdentifier)
        var enumerationOptions: FileManager.DirectoryEnumerationOptions = []
        if !options.includeHidden {
            enumerationOptions.insert(.skipsHiddenFiles)
        }
        if !options.scanPackageContents {
            enumerationOptions.insert(.skipsPackageDescendants)
        }

        var issues: [ScanIssue] = []
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: enumerationOptions,
            errorHandler: { url, error in
                issues.append(ScanIssue(path: url.path, message: error.localizedDescription))
                return true
            }
        ) else {
            throw ReliefError.inaccessiblePath(root.path)
        }

        var rawEntries: [FileEntry] = []
        rawEntries.reserveCapacity(64_000)
        var logicalTotal: Int64 = 0
        var allocatedTotal: Int64 = 0
        var allocatedResourceIdentifiers: Set<String> = []
        allocatedResourceIdentifiers.reserveCapacity(64_000)
        var lastProgressAt = ContinuousClock.now
        let clock = ContinuousClock()

        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let standardizedURL = url.standardizedFileURL
            let path = standardizedURL.path
            if shouldExclude(url: standardizedURL, path: path, options: options) {
                if (try? standardizedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            do {
                let values = try standardizedURL.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    continue
                }
                if options.stayOnVolume,
                   String(describing: values.volumeIdentifier) != rootVolumeID {
                    if values.isDirectory == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                let directory = values.isDirectory == true
                let package = values.isPackage == true
                let logicalSize = directory ? 0 : Int64(values.fileSize ?? 0)
                let resourceIdentifier = values.fileResourceIdentifier.map { String(describing: $0) }
                let rawAllocatedSize = directory ? 0 : Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                let allocatedSize: Int64
                if let resourceIdentifier, !directory {
                    allocatedSize = allocatedResourceIdentifiers.insert(resourceIdentifier).inserted
                        ? rawAllocatedSize
                        : 0
                } else {
                    allocatedSize = rawAllocatedSize
                }
                let entry = FileEntry(
                    path: path,
                    name: standardizedURL.lastPathComponent,
                    isDirectory: directory,
                    isPackage: package,
                    isHidden: values.isHidden == true,
                    logicalSize: logicalSize,
                    allocatedSize: allocatedSize,
                    descendantFileCount: directory ? 0 : 1,
                    modifiedAt: values.contentModificationDate,
                    createdAt: values.creationDate,
                    category: Self.category(
                        for: standardizedURL,
                        contentType: values.contentType,
                        isDirectory: directory,
                        isPackage: package
                    ),
                    contentType: values.contentType?.identifier,
                    resourceIdentifier: resourceIdentifier
                )
                rawEntries.append(entry)
                logicalTotal += logicalSize
                allocatedTotal += allocatedSize
            } catch {
                issues.append(ScanIssue(path: path, message: error.localizedDescription))
            }

            let now = clock.now
            if now - lastProgressAt >= .milliseconds(100) {
                lastProgressAt = now
                await progress?(
                    ScanProgress(
                        currentPath: path,
                        itemCount: rawEntries.count,
                        totalLogicalSize: logicalTotal,
                        totalAllocatedSize: allocatedTotal,
                        elapsed: Date().timeIntervalSince(startedAt)
                    )
                )
            }
        }

        let entries = aggregateDirectories(
            root: root,
            rootValues: rootValues,
            rawEntries: rawEntries,
            logicalTotal: logicalTotal,
            allocatedTotal: allocatedTotal
        )
        await progress?(
            ScanProgress(
                currentPath: root.path,
                itemCount: entries.count,
                totalLogicalSize: logicalTotal,
                totalAllocatedSize: allocatedTotal,
                elapsed: Date().timeIntervalSince(startedAt)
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

    private func shouldExclude(url: URL, path: String, options: ScanOptions) -> Bool {
        if options.excludedNames.contains(url.lastPathComponent) {
            return true
        }
        return options.excludedPathPrefixes.contains { prefix in
            let standardizedPrefix = URL(fileURLWithPath: prefix).standardizedFileURL.path
            return path == standardizedPrefix || path.hasPrefix(standardizedPrefix + "/")
        }
    }

    private func aggregateDirectories(
        root: URL,
        rootValues: URLResourceValues,
        rawEntries: [FileEntry],
        logicalTotal: Int64,
        allocatedTotal: Int64
    ) -> [FileEntry] {
        struct Aggregate {
            var logical: Int64 = 0
            var allocated: Int64 = 0
            var files: Int = 0
            var bytesByCategory: [FileCategory: Int64] = [:]
        }

        func dominantCategory(in aggregate: Aggregate) -> FileCategory? {
            aggregate.bytesByCategory.max(by: { left, right in
                if left.value != right.value {
                    return left.value < right.value
                }
                return left.key.rawValue > right.key.rawValue
            })?.key
        }

        var aggregateByPath: [String: Aggregate] = [:]
        aggregateByPath.reserveCapacity(rawEntries.count / 3)
        for entry in rawEntries where !entry.isDirectory {
            var parent = entry.parentPath
            while parent == root.path || parent.hasPrefix(root.path + "/") {
                var aggregate = aggregateByPath[parent, default: Aggregate()]
                aggregate.logical += entry.logicalSize
                aggregate.allocated += entry.allocatedSize
                aggregate.files += 1
                aggregate.bytesByCategory[entry.category, default: 0] += entry.allocatedSize
                aggregateByPath[parent] = aggregate
                if parent == root.path { break }
                parent = URL(fileURLWithPath: parent).deletingLastPathComponent().path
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
                ? Self.category(for: root, contentType: rootValues.contentType, isDirectory: true, isPackage: true)
                : dominantCategory(in: rootAggregate) ?? .folder,
            contentType: rootValues.contentType?.identifier,
            resourceIdentifier: rootValues.fileResourceIdentifier.map { String(describing: $0) }
        )

        let updated = rawEntries.map { entry -> FileEntry in
            guard entry.isDirectory, let aggregate = aggregateByPath[entry.path] else {
                return entry
            }
            var result = entry
            result.logicalSize = aggregate.logical
            result.allocatedSize = aggregate.allocated
            result.descendantFileCount = aggregate.files
            if !result.isPackage,
               let dominant = dominantCategory(in: aggregate) {
                result.category = dominant
            }
            return result
        }
        return [rootEntry] + updated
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
