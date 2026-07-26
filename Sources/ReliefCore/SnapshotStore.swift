import Foundation
import os

public actor SnapshotStore {
    private struct EncodedChunk: Sendable {
        var index: Int
        var data: Data
    }

    private struct ChunkDescriptor: Sendable {
        var index: Int
        var range: Range<Int>
    }

    private struct DecodedChunk: Sendable {
        var index: Int
        var entries: [FileEntry]
    }

    private struct ArchiveHeader: Codable {
        var version: Int
        var id: UUID
        var rootPath: String
        var volumeName: String?
        var startedAt: Date
        var finishedAt: Date
        var options: ScanOptions
        var issues: [ScanIssue]
        var entryCount: Int
        var summary: ScanSummary

        init(snapshot: ScanSnapshot) {
            version = 2
            id = snapshot.id
            rootPath = snapshot.rootPath
            volumeName = snapshot.volumeName
            startedAt = snapshot.startedAt
            finishedAt = snapshot.finishedAt
            options = snapshot.options
            issues = snapshot.issues
            entryCount = snapshot.entries.count
            summary = snapshot.summary()
        }

        func snapshot(entries: [FileEntry]) -> ScanSnapshot {
            ScanSnapshot(
                id: id,
                rootPath: rootPath,
                volumeName: volumeName,
                startedAt: startedAt,
                finishedAt: finishedAt,
                options: options,
                entries: entries,
                issues: issues
            )
        }
    }

    private static let archiveMagic = Data("RELIEF02".utf8)
    private static let entryChunkSize = 4_096
    private static let maximumHeaderBytes = 64 * 1_024 * 1_024
    private static let maximumChunkBytes = 128 * 1_024 * 1_024
    private static let signposter = OSSignposter(
        subsystem: "com.relief.mac",
        category: "SnapshotStore"
    )

    private let directory: URL
    private let encoder: PropertyListEncoder
    private let decoder = PropertyListDecoder()
    private let legacyMigrationByteLimit: Int64

    public init(directory: URL? = nil, legacyMigrationByteLimit: Int64? = nil) {
        self.directory = directory ?? Self.defaultDirectory
        let physicalMemory = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
        self.legacyMigrationByteLimit = legacyMigrationByteLimit
            ?? min(max(physicalMemory / 32, 64 * 1_024 * 1_024), 512 * 1_024 * 1_024)
        encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relief", isDirectory: true)
            .appendingPathComponent("Snapshots", isDirectory: true)
    }

    @discardableResult
    public func save(
        _ snapshot: ScanSnapshot,
        progress: (@Sendable (SnapshotSaveProgress) async -> Void)? = nil
    ) async throws -> ScanSummary {
        let signpostID = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("Save", id: signpostID)
        defer { Self.signposter.endInterval("Save", interval) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = url(for: snapshot.id)
        let temporary = directory
            .appendingPathComponent(".\(snapshot.id.uuidString)-\(UUID().uuidString)")
            .appendingPathExtension("relieftmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var shouldRemoveTemporary = true
        defer {
            if shouldRemoveTemporary {
                try? FileManager.default.removeItem(at: temporary)
            }
        }

        let handle = try FileHandle(forWritingTo: temporary)
        do {
            let headerData = try encoder.encode(ArchiveHeader(snapshot: snapshot))
            try handle.write(contentsOf: Self.archiveMagic)
            try handle.write(contentsOf: Self.encodedUInt64(UInt64(headerData.count)))
            try handle.write(contentsOf: headerData)

            try await writeEntryChunks(
                snapshot.entries,
                to: handle,
                progress: progress
            )
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        shouldRemoveTemporary = false

        let storageBytes = try fileSize(at: destination)
        let summary = snapshot.summary(storageBytes: storageBytes)
        try encoder.encode(summary).write(
            to: summaryURL(for: snapshot.id),
            options: [.atomic, .completeFileProtection]
        )
        return summary
    }

    private func writeEntryChunks(
        _ entries: [FileEntry],
        to handle: FileHandle,
        progress: (@Sendable (SnapshotSaveProgress) async -> Void)?
    ) async throws {
        guard !entries.isEmpty else { throw ReliefError.invalidSnapshot }
        let chunkCount = (entries.count + Self.entryChunkSize - 1) / Self.entryChunkSize
        let processorCount = ProcessInfo.processInfo.activeProcessorCount
        let concurrency = min(max(processorCount / 2, 2), 8, chunkCount)
        var lastProgressAt = ContinuousClock.now
        let clock = ContinuousClock()
        let startedAt = clock.now

        try await withThrowingTaskGroup(of: EncodedChunk.self) { group in
            var nextToSchedule = 0
            var nextToWrite = 0
            var pending: [Int: EncodedChunk] = [:]
            pending.reserveCapacity(concurrency)

            while nextToSchedule < concurrency {
                let chunkIndex = nextToSchedule
                group.addTask(priority: .userInitiated) {
                    try Self.encodeChunk(entries, at: chunkIndex)
                }
                nextToSchedule += 1
            }

            while let encoded = try await group.next() {
                try Task.checkCancellation()
                pending[encoded.index] = encoded
                while let contiguous = pending.removeValue(forKey: nextToWrite) {
                    try handle.write(contentsOf: Self.encodedUInt64(UInt64(contiguous.data.count)))
                    try handle.write(contentsOf: contiguous.data)
                    nextToWrite += 1

                    let now = clock.now
                    if now - lastProgressAt >= .milliseconds(100)
                        || nextToWrite == chunkCount {
                        lastProgressAt = now
                        await progress?(
                            SnapshotSaveProgress(
                                writtenEntries: min(
                                    nextToWrite * Self.entryChunkSize,
                                    entries.count
                                ),
                                totalEntries: entries.count,
                                elapsed: Self.seconds(startedAt.duration(to: now))
                            )
                        )
                    }
                }

                if nextToSchedule < chunkCount {
                    let chunkIndex = nextToSchedule
                    group.addTask(priority: .userInitiated) {
                        try Self.encodeChunk(entries, at: chunkIndex)
                    }
                    nextToSchedule += 1
                }
            }
        }
    }

    private static func encodeChunk(
        _ entries: [FileEntry],
        at chunkIndex: Int
    ) throws -> EncodedChunk {
        try Task.checkCancellation()
        let start = chunkIndex * entryChunkSize
        let end = min(start + entryChunkSize, entries.count)
        guard start < end else { throw ReliefError.invalidSnapshot }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(Array(entries[start..<end]))
        guard data.count <= maximumChunkBytes else {
            throw ReliefError.invalidSnapshot
        }
        return EncodedChunk(index: chunkIndex, data: data)
    }

    public func load(
        id: UUID,
        progress: (@Sendable (SnapshotLoadProgress) async -> Void)? = nil
    ) async throws -> ScanSnapshot {
        let scanURL = url(for: id)
        if try isCurrentArchive(at: scanURL) {
            let snapshot = try await loadCurrentArchive(at: scanURL, progress: progress)
            guard snapshot.id == id, snapshot.rootEntry != nil else {
                throw ReliefError.invalidSnapshot
            }
            return snapshot
        }
        if !FileManager.default.fileExists(atPath: summaryURL(for: id).path),
           try fileSize(at: scanURL) > legacyMigrationByteLimit {
            throw ReliefError.snapshotRequiresRescan
        }
        let data = try Data(contentsOf: scanURL, options: .mappedIfSafe)
        let snapshot = try decoder.decode(ScanSnapshot.self, from: data)
        guard snapshot.id == id, snapshot.rootEntry != nil else {
            throw ReliefError.invalidSnapshot
        }
        return snapshot
    }

    public func summaries() throws -> [ScanSummary] {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return []
        }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        var summaries: [ScanSummary] = []
        for url in urls.filter({ $0.pathExtension == "reliefscan" }) {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
                continue
            }
            let storageBytes = (try? fileSize(at: url)) ?? 0
            let companionURL = summaryURL(for: id)
            if let data = try? Data(contentsOf: companionURL, options: .mappedIfSafe),
               var summary = try? decoder.decode(ScanSummary.self, from: data),
               summary.id == id {
                summary.storageBytes = storageBytes
                summaries.append(summary)
                continue
            }

            if (try? isCurrentArchive(at: url)) == true,
               var summary = try? readCurrentArchiveHeader(at: url).summary {
                summary.storageBytes = storageBytes
                try? encoder.encode(summary).write(
                    to: companionURL,
                    options: [.atomic, .completeFileProtection]
                )
                summaries.append(summary)
                continue
            }

            if storageBytes > legacyMigrationByteLimit {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                summaries.append(ScanSummary(
                    id: id,
                    rootPath: "Run a fresh scan for accurate totals",
                    volumeName: nil,
                    startedAt: values?.contentModificationDate ?? .distantPast,
                    finishedAt: values?.contentModificationDate ?? .distantPast,
                    totalSize: 0,
                    fileCount: 0,
                    issueCount: 0,
                    storageBytes: storageBytes,
                    availability: .requiresRescan
                ))
                continue
            }

            guard
                let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                let snapshot = try? decoder.decode(ScanSnapshot.self, from: data)
            else {
                continue
            }
            let summary = snapshot.summary(storageBytes: storageBytes)
            try? encoder.encode(summary).write(
                to: companionURL,
                options: [.atomic, .completeFileProtection]
            )
            summaries.append(summary)
        }
        return summaries.sorted { $0.finishedAt > $1.finishedAt }
    }

    public func delete(id: UUID) throws {
        for destination in [url(for: id), summaryURL(for: id)] {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
        }
    }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: false)
            .appendingPathExtension("reliefscan")
    }

    private func summaryURL(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: false)
            .appendingPathExtension("reliefsummary")
    }

    private func fileSize(at url: URL) throws -> Int64 {
        Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    private func isCurrentArchive(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: Self.archiveMagic.count) == Self.archiveMagic
    }

    private func readCurrentArchiveHeader(at url: URL) throws -> ArchiveHeader {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try readCurrentArchiveHeader(from: handle)
    }

    private func readCurrentArchiveHeader(from handle: FileHandle) throws -> ArchiveHeader {
        guard try handle.read(upToCount: Self.archiveMagic.count) == Self.archiveMagic else {
            throw ReliefError.invalidSnapshot
        }
        let headerLength = try readLength(from: handle, maximum: Self.maximumHeaderBytes)
        guard let data = try handle.read(upToCount: headerLength), data.count == headerLength else {
            throw ReliefError.invalidSnapshot
        }
        let header = try decoder.decode(ArchiveHeader.self, from: data)
        guard header.version == 2, header.entryCount > 0 else {
            throw ReliefError.invalidSnapshot
        }
        return header
    }

    private func loadCurrentArchive(
        at url: URL,
        progress: (@Sendable (SnapshotLoadProgress) async -> Void)?
    ) async throws -> ScanSnapshot {
        let signpostID = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("Load", id: signpostID)
        defer { Self.signposter.endInterval("Load", interval) }

        let handle = try FileHandle(forReadingFrom: url)
        let header: ArchiveHeader
        var descriptors: [ChunkDescriptor] = []
        do {
            header = try readCurrentArchiveHeader(from: handle)
            let chunkCount = (header.entryCount + Self.entryChunkSize - 1) / Self.entryChunkSize
            descriptors.reserveCapacity(chunkCount)
            for index in 0..<chunkCount {
                try Task.checkCancellation()
                let length = try readLength(from: handle, maximum: Self.maximumChunkBytes)
                let offset = try handle.offset()
                guard offset <= UInt64(Int.max),
                      length <= Int.max - Int(offset)
                else {
                    throw ReliefError.invalidSnapshot
                }
                descriptors.append(
                    ChunkDescriptor(
                        index: index,
                        range: Int(offset)..<(Int(offset) + length)
                    )
                )
                try handle.seek(toOffset: offset + UInt64(length))
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        let archive = try Data(contentsOf: url, options: .mappedIfSafe)
        guard descriptors.last?.range.upperBound ?? 0 <= archive.count else {
            throw ReliefError.invalidSnapshot
        }
        var entries: [FileEntry] = []
        entries.reserveCapacity(header.entryCount)
        let processorCount = ProcessInfo.processInfo.activeProcessorCount
        let concurrency = min(max(processorCount / 2, 2), 8, descriptors.count)
        let clock = ContinuousClock()
        var lastProgressAt = clock.now
        let startedAt = clock.now

        try await withThrowingTaskGroup(of: DecodedChunk.self) { group in
            var nextToSchedule = 0
            var nextToAppend = 0
            var pending: [Int: [FileEntry]] = [:]
            pending.reserveCapacity(concurrency)

            while nextToSchedule < concurrency {
                let descriptor = descriptors[nextToSchedule]
                group.addTask(priority: .userInitiated) {
                    try Self.decodeChunk(from: archive, descriptor: descriptor)
                }
                nextToSchedule += 1
            }

            while let decoded = try await group.next() {
                try Task.checkCancellation()
                pending[decoded.index] = decoded.entries
                while let contiguous = pending.removeValue(forKey: nextToAppend) {
                    guard !contiguous.isEmpty,
                          entries.count + contiguous.count <= header.entryCount
                    else {
                        throw ReliefError.invalidSnapshot
                    }
                    entries.append(contentsOf: contiguous)
                    nextToAppend += 1

                    let now = clock.now
                    if now - lastProgressAt >= .milliseconds(100)
                        || entries.count == header.entryCount {
                        lastProgressAt = now
                        await progress?(
                            SnapshotLoadProgress(
                                loadedEntries: entries.count,
                                totalEntries: header.entryCount,
                                elapsed: Self.seconds(startedAt.duration(to: now))
                            )
                        )
                    }
                }

                if nextToSchedule < descriptors.count {
                    let descriptor = descriptors[nextToSchedule]
                    group.addTask(priority: .userInitiated) {
                        try Self.decodeChunk(from: archive, descriptor: descriptor)
                    }
                    nextToSchedule += 1
                }
            }
        }
        guard entries.count == header.entryCount else {
            throw ReliefError.invalidSnapshot
        }
        return header.snapshot(entries: entries)
    }

    private static func decodeChunk(
        from archive: Data,
        descriptor: ChunkDescriptor
    ) throws -> DecodedChunk {
        try Task.checkCancellation()
        let decoder = PropertyListDecoder()
        let entries = try decoder.decode(
            [FileEntry].self,
            from: archive.subdata(in: descriptor.range)
        )
        return DecodedChunk(index: descriptor.index, entries: entries)
    }

    private func readLength(from handle: FileHandle, maximum: Int) throws -> Int {
        guard let data = try handle.read(upToCount: 8),
              data.count == 8
        else {
            throw ReliefError.invalidSnapshot
        }
        let value = data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard value > 0, value <= UInt64(maximum), value <= UInt64(Int.max) else {
            throw ReliefError.invalidSnapshot
        }
        return Int(value)
    }

    private static func encodedUInt64(_ value: UInt64) -> Data {
        Data([
            UInt8((value >> 56) & 0xff),
            UInt8((value >> 48) & 0xff),
            UInt8((value >> 40) & 0xff),
            UInt8((value >> 32) & 0xff),
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ])
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}

public actor RuleStore {
    private let directory: URL
    private let rulesURL: URL
    private let historyURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relief", isDirectory: true)
        self.directory = base
        rulesURL = base.appendingPathComponent("CleanupRules.json")
        historyURL = base.appendingPathComponent("CleanupHistory.json")
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        decoder = JSONDecoder()
    }

    public func loadRules() throws -> [CleanupRule] {
        guard FileManager.default.fileExists(atPath: rulesURL.path) else { return [] }
        return try decoder.decode([CleanupRule].self, from: Data(contentsOf: rulesURL))
    }

    public func saveRules(_ rules: [CleanupRule]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(rules).write(to: rulesURL, options: [.atomic, .completeFileProtection])
    }

    public func loadHistory() throws -> [CleanupRun] {
        guard FileManager.default.fileExists(atPath: historyURL.path) else { return [] }
        return try decoder.decode([CleanupRun].self, from: Data(contentsOf: historyURL))
    }

    public func appendHistory(_ run: CleanupRun, maximumEntries: Int = 500) throws {
        var history = (try? loadHistory()) ?? []
        history.insert(run, at: 0)
        if history.count > maximumEntries {
            history.removeLast(history.count - maximumEntries)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(history).write(to: historyURL, options: [.atomic, .completeFileProtection])
    }
}
