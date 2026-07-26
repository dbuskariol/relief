import Foundation
import os

public actor SnapshotStore {
    private static let signposter = OSSignposter(
        subsystem: "com.relief.mac",
        category: "SnapshotStore"
    )

    private let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory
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
        let destination = url(for: snapshot.id)
        let storageBytes = try await DiskSnapshotIndex(url: destination).build(
            from: snapshot,
            progress: progress
        )
        return snapshot.summary(storageBytes: storageBytes)
    }

    public func index(id: UUID) async throws -> DiskSnapshotIndex {
        let scanURL = url(for: id)
        guard FileManager.default.fileExists(atPath: scanURL.path) else {
            throw ReliefError.invalidSnapshot
        }
        let index = DiskSnapshotIndex(url: scanURL)
        guard try await index.metadata().id == id else {
            throw ReliefError.invalidSnapshot
        }
        return index
    }

    public func summaries() async throws -> [ScanSummary] {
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
                throw ReliefError.invalidSnapshot
            }
            let metadata = try await DiskSnapshotIndex(url: url).metadata()
            guard metadata.id == id else {
                throw ReliefError.invalidSnapshot
            }
            summaries.append(metadata.summary)
        }
        return summaries.sorted { $0.finishedAt > $1.finishedAt }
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
