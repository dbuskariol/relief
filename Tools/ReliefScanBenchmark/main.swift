import Darwin
import Foundation
import ReliefCore

@main
enum ReliefScanBenchmark {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--snapshot", arguments.count == 2 {
            try await benchmarkSnapshot(at: URL(fileURLWithPath: arguments[1]))
            return
        }
        guard let path = arguments.first else {
            FileHandle.standardError.write(
                Data(
                    """
                    usage:
                      ReliefScanBenchmark <path> [workers]
                      ReliefScanBenchmark --snapshot <path-to-reliefscan>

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

    private static func benchmarkSnapshot(at url: URL) async throws {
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
    }

    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
