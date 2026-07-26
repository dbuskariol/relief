import CryptoKit
import Foundation
import os

public struct DuplicateFinder: Sendable {
    private static let signposter = OSSignposter(
        subsystem: "com.relief.mac",
        category: "DuplicateAnalysis"
    )

    public init() {}

    public func findDuplicates(
        in entries: [FileEntry],
        minimumSize: Int64 = 1_000_000,
        progress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async -> [DuplicateGroup] {
        let signpostID = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("HashCandidates", id: signpostID)
        defer { Self.signposter.endInterval("HashCandidates", interval) }
        let sizeCandidates = Dictionary(
            grouping: entries.filter {
                !$0.isDirectory && $0.logicalSize >= minimumSize && FileManager.default.isReadableFile(atPath: $0.path)
            },
            by: \.logicalSize
        )
        .values
        .filter { $0.count > 1 }
        .flatMap { $0 }

        var quickGroups: [String: [FileEntry]] = [:]
        for (index, entry) in sizeCandidates.enumerated() {
            if Task.isCancelled { return [] }
            if let hash = quickHash(url: URL(fileURLWithPath: entry.path), size: entry.logicalSize) {
                quickGroups["\(entry.logicalSize):\(hash)", default: []].append(entry)
            }
            if index.isMultiple(of: 8) {
                await progress?(index + 1, sizeCandidates.count)
            }
        }

        var fullGroups: [String: [FileEntry]] = [:]
        let fullCandidates = quickGroups.values.filter { $0.count > 1 }.flatMap { $0 }
        for (index, entry) in fullCandidates.enumerated() {
            if Task.isCancelled { return [] }
            if let hash = fullHash(url: URL(fileURLWithPath: entry.path)) {
                fullGroups["\(entry.logicalSize):\(hash)", default: []].append(entry)
            }
            if index.isMultiple(of: 4) {
                await progress?(index + 1, fullCandidates.count)
            }
        }

        return fullGroups
            .filter { $0.value.count > 1 }
            .map { key, values in
                DuplicateGroup(
                    id: key,
                    size: values[0].logicalSize,
                    paths: values.map(\.path).sorted()
                )
            }
            .sorted { $0.reclaimableSize > $1.reclaimableSize }
    }

    private func quickHash(url: URL, size: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            var hasher = SHA256()
            if let first = try handle.read(upToCount: 65_536) {
                hasher.update(data: first)
            }
            if size > 65_536 {
                try handle.seek(toOffset: UInt64(max(size - 65_536, 0)))
                if let last = try handle.read(upToCount: 65_536) {
                    hasher.update(data: last)
                }
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }

    private func fullHash(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            var hasher = SHA256()
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
                if Task.isCancelled { return nil }
                hasher.update(data: data)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }
}
