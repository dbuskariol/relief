import Foundation

public actor SnapshotStore {
    private let directory: URL
    private let encoder: PropertyListEncoder
    private let decoder = PropertyListDecoder()

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory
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
        return snapshot.summary(storageBytes: Int64(data.count))
    }

    public func load(id: UUID) throws -> ScanSnapshot {
        let data = try Data(contentsOf: url(for: id), options: .mappedIfSafe)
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
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        return urls
            .filter { $0.pathExtension == "reliefscan" }
            .compactMap { url in
                guard
                    let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                    let snapshot = try? decoder.decode(ScanSnapshot.self, from: data)
                else {
                    return nil
                }
                return snapshot.summary(storageBytes: Int64(data.count))
            }
            .sorted { $0.finishedAt > $1.finishedAt }
    }

    public func delete(id: UUID) throws {
        let destination = url(for: id)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
    }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: false)
            .appendingPathExtension("reliefscan")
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

