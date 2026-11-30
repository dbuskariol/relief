import Foundation

public struct FullDiskAccessStatus: Equatable, Sendable {
    public var hasLikelyFullDiskAccess: Bool
    public var readableProbePath: String?
    public var checkedPaths: [String]

    public init(
        hasLikelyFullDiskAccess: Bool,
        readableProbePath: String?,
        checkedPaths: [String]
    ) {
        self.hasLikelyFullDiskAccess = hasLikelyFullDiskAccess
        self.readableProbePath = readableProbePath
        self.checkedPaths = checkedPaths
    }
}

/// Probes standard TCC-protected user directories to infer Full Disk Access.
///
/// macOS does not publish a direct Full Disk Access entitlement-status API.
/// A protected-directory readability probe is therefore the most reliable
/// non-invasive signal available to a regular app.
public struct FullDiskAccessProbe: Sendable {
    public init() {}

    public func check(fileManager: FileManager = .default) -> FullDiskAccessStatus {
        let home = fileManager.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Safari",
            "\(home)/Library/Application Support/com.apple.TCC"
        ]

        for path in candidates where fileManager.isReadableFile(atPath: path) {
            return FullDiskAccessStatus(
                hasLikelyFullDiskAccess: true,
                readableProbePath: path,
                checkedPaths: candidates
            )
        }
        return FullDiskAccessStatus(
            hasLikelyFullDiskAccess: false,
            readableProbePath: nil,
            checkedPaths: candidates
        )
    }
}

public actor ScanRootStore {
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    public init(fileURL: URL? = nil) {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("Relief", isDirectory: true)
        self.fileURL = fileURL ?? base.appendingPathComponent("ScanRoots.json")
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    public func locations() throws -> [FileLocation] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        return try decoder.decode([FileLocation].self, from: Data(contentsOf: fileURL))
    }

    public func save(_ location: FileLocation) throws {
        var saved = (try? locations()) ?? []
        saved.removeAll { $0.path == location.path }
        saved.insert(location, at: 0)
        if saved.count > 32 {
            saved.removeLast(saved.count - 32)
        }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(saved).write(
            to: fileURL,
            options: [.atomic, .completeFileProtection]
        )
    }

    public func location(for path: String) throws -> FileLocation? {
        try locations().first { $0.path == path }
    }
}
