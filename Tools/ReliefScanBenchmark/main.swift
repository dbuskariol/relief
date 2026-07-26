import Darwin
import Foundation
import ReliefCore

@main
enum ReliefScanBenchmark {
    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard let path = arguments.first else {
            FileHandle.standardError.write(
                Data("usage: ReliefScanBenchmark <path> [workers]\n".utf8)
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
}
