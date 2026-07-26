import Darwin
import Foundation
import ReliefCore

@main
enum ReliefScanBenchmark {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--snapshot", arguments.count == 2 || arguments.count == 3 {
            try await benchmarkSnapshot(
                at: URL(fileURLWithPath: arguments[1]),
                resave: arguments.dropFirst(2).first == "--resave"
            )
            return
        }
        if arguments.first == "--disk-index", arguments.count == 2 {
            try await benchmarkDiskIndex(
                for: URL(fileURLWithPath: arguments[1])
            )
            return
        }
        guard let path = arguments.first else {
            FileHandle.standardError.write(
                Data(
                    """
                    usage:
                      ReliefScanBenchmark <path> [workers]
                      ReliefScanBenchmark --snapshot <path-to-reliefscan> [--resave]
                      ReliefScanBenchmark --disk-index <path-to-reliefscan>

                    """.utf8
                )
            )
            exit(64)
        }
        let workers = arguments.dropFirst().first.flatMap(Int.init)
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let clock = ContinuousClock()
        let started = clock.now
        let snapshot = try await FileScanner(
            concurrentDirectoryLimit: workers
        ).scan(root: root)
        let elapsed = started.duration(to: clock.now)
        let components = elapsed.components
        let seconds = Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
        let rate = seconds > 0 ? Double(snapshot.entries.count) / seconds : 0
        let workerDescription = workers.map(String.init) ?? "automatic"

        print("path: \(root.path)")
        print("workers: \(workerDescription)")
        print("entries: \(snapshot.entries.count)")
        print("files: \(snapshot.fileCount)")
        print("issues: \(snapshot.issues.count)")
        print(String(format: "seconds: %.3f", seconds))
        print(String(format: "entries_per_second: %.0f", rate))
    }

    private static func benchmarkSnapshot(at url: URL, resave: Bool) async throws {
        guard url.pathExtension == "reliefscan",
              let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let store = SnapshotStore(directory: url.deletingLastPathComponent())
        let clock = ContinuousClock()

        let loadStarted = clock.now
        let snapshot = try await store.load(id: id)
        let loadSeconds = seconds(loadStarted.duration(to: clock.now))

        let indexStarted = clock.now
        let index = ScanIndex.make(for: snapshot)
        let indexSeconds = seconds(indexStarted.duration(to: clock.now))

        print("path: \(url.path)")
        print("entries: \(snapshot.entries.count)")
        print(String(format: "load_seconds: %.3f", loadSeconds))
        print(String(format: "index_seconds: %.3f", indexSeconds))
        print("indexed_parents: \(index.childIndexes.count)")
        print("bounded_cleanup_entries: \(index.cleanupEntries.count)")

        if resave {
            let temporaryDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("ReliefSnapshotBenchmark-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
            let destinationStore = SnapshotStore(directory: temporaryDirectory)
            let saveStarted = clock.now
            let summary = try await destinationStore.save(snapshot)
            let saveSeconds = seconds(saveStarted.duration(to: clock.now))
            print(String(format: "save_seconds: %.3f", saveSeconds))
            print("saved_bytes: \(summary.storageBytes)")
        }
    }

    private static func benchmarkDiskIndex(for url: URL) async throws {
        guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let source = SnapshotStore(directory: url.deletingLastPathComponent())
        let snapshot = try await source.load(id: id)
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReliefDiskIndexBenchmark-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let databaseURL = temporaryDirectory.appendingPathComponent("snapshot.sqlite")
        let index = DiskSnapshotIndex(url: databaseURL)
        let clock = ContinuousClock()
        let started = clock.now
        let bytes = try await index.build(from: snapshot)
        let elapsed = seconds(started.duration(to: clock.now))

        print("entries: \(snapshot.entries.count)")
        print(String(format: "disk_index_seconds: %.3f", elapsed))
        print("disk_index_bytes: \(bytes)")
    }

    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
