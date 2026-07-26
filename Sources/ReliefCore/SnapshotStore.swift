import Foundation

public actor SnapshotStore {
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
        let data = try encoder.encode(snapshot)
        let destination = url(for: snapshot.id)
        try data.write(to: destination, options: [.atomic, .completeFileProtection])
        let summary = snapshot.summary(storageBytes: Int64(data.count))
        try encoder.encode(summary).write(
            to: summaryURL(for: snapshot.id),
            options: [.atomic, .completeFileProtection]
        )
        return summary
    }

    public func load(id: UUID) throws -> ScanSnapshot {
        let scanURL = url(for: id)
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
