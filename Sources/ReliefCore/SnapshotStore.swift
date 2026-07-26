import Foundation

public actor SnapshotStore {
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
    public func save(_ snapshot: ScanSnapshot) throws -> ScanSummary {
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

            var offset = 0
            while offset < snapshot.entries.count {
                try Task.checkCancellation()
                let end = min(offset + Self.entryChunkSize, snapshot.entries.count)
                let chunk = Array(snapshot.entries[offset..<end])
                let chunkData = try encoder.encode(chunk)
                guard chunkData.count <= Self.maximumChunkBytes else {
                    throw ReliefError.invalidSnapshot
                }
                try handle.write(contentsOf: Self.encodedUInt64(UInt64(chunkData.count)))
                try handle.write(contentsOf: chunkData)
                offset = end
            }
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

    public func load(id: UUID) throws -> ScanSnapshot {
        let scanURL = url(for: id)
        if try isCurrentArchive(at: scanURL) {
            let snapshot = try loadCurrentArchive(at: scanURL)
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

    private func loadCurrentArchive(at url: URL) throws -> ScanSnapshot {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try readCurrentArchiveHeader(from: handle)
        var entries: [FileEntry] = []
        entries.reserveCapacity(header.entryCount)

        while entries.count < header.entryCount {
            try Task.checkCancellation()
            let chunkLength = try readLength(from: handle, maximum: Self.maximumChunkBytes)
            guard let data = try handle.read(upToCount: chunkLength), data.count == chunkLength else {
                throw ReliefError.invalidSnapshot
            }
            let chunk = try decoder.decode([FileEntry].self, from: data)
            guard !chunk.isEmpty, entries.count + chunk.count <= header.entryCount else {
                throw ReliefError.invalidSnapshot
            }
            entries.append(contentsOf: chunk)
        }
        return header.snapshot(entries: entries)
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
