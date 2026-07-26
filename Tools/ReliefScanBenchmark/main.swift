import Darwin
import Foundation
import ReliefCore

@main
enum ReliefScanBenchmark {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--disk-index", arguments.count == 2 {
            try await benchmarkDiskIndex(
                at: URL(fileURLWithPath: arguments[1])
            )
            return
        }
        guard let path = arguments.first else {
            FileHandle.standardError.write(
                Data(
                    """
                    usage:
                      ReliefScanBenchmark <path> [workers]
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

    private static func benchmarkDiskIndex(at url: URL) async throws {
        guard url.pathExtension == "reliefscan" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let index = DiskSnapshotIndex(url: url)
        let clock = ContinuousClock()

        let started = clock.now
        let metadata = try await index.metadata()
        let metadataSeconds = seconds(started.duration(to: clock.now))

        let navigationStarted = clock.now
        let rootEntries = try await index.children(of: metadata.rootPath)
        let navigationSeconds = seconds(navigationStarted.duration(to: clock.now))

        print("path: \(url.path)")
        print("entries: \(metadata.entryCount)")
        print("root_entries: \(rootEntries.count)")
        print(String(format: "metadata_seconds: %.3f", metadataSeconds))
        print(String(format: "root_navigation_seconds: %.3f", navigationSeconds))
    }

    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
