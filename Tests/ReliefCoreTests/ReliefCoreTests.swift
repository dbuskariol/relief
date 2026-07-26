import Foundation
import Testing
@testable import ReliefCore

@Suite("File scanner")
struct FileScannerTests {
    @Test("Scanner aggregates nested file sizes and counts")
    func aggregatesDirectories() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2_048).write(to: root.appendingPathComponent("first.bin"))
        try Data(repeating: 2, count: 4_096).write(to: nested.appendingPathComponent("second.bin"))

        let snapshot = try await FileScanner().scan(root: root)
        let rootEntry = try #require(snapshot.rootEntry)
        let nestedEntry = try #require(snapshot.entries.first { $0.path == nested.path })

        #expect(rootEntry.logicalSize == 6_144)
        #expect(rootEntry.descendantFileCount == 2)
        #expect(nestedEntry.logicalSize == 4_096)
        #expect(nestedEntry.descendantFileCount == 1)
        #expect(snapshot.fileCount == 2)
    }

    @Test("Startup-volume paths remain inside the root aggregation boundary")
    func startupVolumeAggregationBoundary() {
        #expect(FileScanner.isWithinRoot("/Users", rootPath: "/"))
        #expect(FileScanner.isWithinRoot("/Users/test/Documents", rootPath: "/"))
        #expect(FileScanner.isWithinRoot("/", rootPath: "/"))
        #expect(FileScanner.isWithinRoot("/Users/test/Documents", rootPath: "/Users/test"))
        #expect(!FileScanner.isWithinRoot("/Users/testing", rootPath: "/Users/test"))
    }

    @Test("Nested APFS volume roots are not traversed with volume confinement")
    func nestedVolumeBoundary() {
        #expect(FileScanner.shouldTraverse(
            stayOnVolume: true,
            rootVolumeID: "startup",
            itemVolumeID: "startup",
            itemIsVolumeRoot: false
        ))
        #expect(!FileScanner.shouldTraverse(
            stayOnVolume: true,
            rootVolumeID: "startup",
            itemVolumeID: "startup",
            itemIsVolumeRoot: true
        ))
        #expect(!FileScanner.shouldTraverse(
            stayOnVolume: true,
            rootVolumeID: "startup",
            itemVolumeID: "external",
            itemIsVolumeRoot: false
        ))
        #expect(FileScanner.shouldTraverse(
            stayOnVolume: false,
            rootVolumeID: "startup",
            itemVolumeID: "external",
            itemIsVolumeRoot: true
        ))
    }

    @Test("Scanner honors excluded names and paths")
    func exclusions() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let ignored = root.appendingPathComponent(".Trash", isDirectory: true)
        let excluded = root.appendingPathComponent("Build", isDirectory: true)
        try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: true)
        try Data([1]).write(to: ignored.appendingPathComponent("ignored"))
        try Data([2]).write(to: excluded.appendingPathComponent("excluded"))
        try Data([3]).write(to: root.appendingPathComponent("kept"))

        let options = ScanOptions(excludedPathPrefixes: [excluded.path])
        let snapshot = try await FileScanner().scan(root: root, options: options)

        #expect(snapshot.fileCount == 1)
        #expect(snapshot.entries.contains { $0.name == "kept" })
        #expect(!snapshot.entries.contains { $0.path.hasPrefix(ignored.path) })
        #expect(!snapshot.entries.contains { $0.path.hasPrefix(excluded.path) })
    }

    @Test("Hard links only consume allocated space once")
    func hardLinks() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.bin")
        let linked = root.appendingPathComponent("linked.bin")
        try Data(repeating: 3, count: 65_536).write(to: original)
        try FileManager.default.linkItem(at: original, to: linked)

        let snapshot = try await FileScanner().scan(root: root)
        let files = snapshot.entries.filter { !$0.isDirectory }

        #expect(files.count == 2)
        #expect(files.reduce(0) { $0 + $1.logicalSize } == 131_072)
        #expect(files.filter { $0.allocatedSize > 0 }.count == 1)
        #expect(files.reduce(0) { $0 + $1.allocatedSize } == snapshot.totalSize)
    }

    @Test("Hard-link allocation has one stable canonical path")
    func hardLinkCanonicalPath() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let later = root.appendingPathComponent("z-original.bin")
        let canonical = root.appendingPathComponent("a-link.bin")
        try Data(repeating: 4, count: 65_536).write(to: later)
        try FileManager.default.linkItem(at: later, to: canonical)

        let serial = try await FileScanner(concurrentDirectoryLimit: 1).scan(root: root)
        let parallel = try await FileScanner(concurrentDirectoryLimit: 8).scan(root: root)

        for snapshot in [serial, parallel] {
            #expect(snapshot.entries.first { $0.path == canonical.path }?.allocatedSize ?? 0 > 0)
            #expect(snapshot.entries.first { $0.path == later.path }?.allocatedSize == 0)
        }
    }

    @Test("Directories inherit their dominant file category")
    func dominantDirectoryCategory() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 32_768).write(to: media.appendingPathComponent("cover.jpg"))
        try Data(repeating: 2, count: 262_144).write(to: media.appendingPathComponent("clip.mp4"))

        let snapshot = try await FileScanner().scan(root: root)
        let mediaEntry = try #require(snapshot.entries.first { $0.path == media.path })

        #expect(mediaEntry.category == .movie)
        #expect(snapshot.rootEntry?.category == .movie)
    }

    @Test("Pause preserves traversal state and resume completes the same scan")
    func pauseAndResume() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for directoryIndex in 0..<24 {
            let directory = root.appendingPathComponent("Directory-\(directoryIndex)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for fileIndex in 0..<12 {
                try Data(repeating: UInt8(fileIndex), count: 128).write(
                    to: directory.appendingPathComponent("File-\(fileIndex).bin")
                )
            }
        }

        let control = ScanControl()
        await control.pause()
        let completion = CompletionFlag()
        let task = Task {
            let snapshot = try await FileScanner(concurrentDirectoryLimit: 4).scan(
                root: root,
                control: control
            )
            await completion.markComplete()
            return snapshot
        }

        try await Task.sleep(for: .milliseconds(50))
        #expect(await control.currentState == .paused)
        #expect(await completion.isComplete == false)

        await control.resume()
        let snapshot = try await task.value
        #expect(snapshot.fileCount == 288)
        #expect(await completion.isComplete)
    }

    @Test("Pause remains cooperative during final aggregation")
    func pauseDuringFinalization() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<4_200 {
            try Data([UInt8(index % 255)]).write(
                to: root.appendingPathComponent("File-\(index).bin")
            )
        }

        let control = ScanControl()
        let reachedFinalization = CompletionFlag()
        let completion = CompletionFlag()
        let task = Task {
            let snapshot = try await FileScanner(concurrentDirectoryLimit: 4).scan(
                root: root,
                control: control
            ) { progress in
                if progress.phase == .finalizing, await !reachedFinalization.isComplete {
                    await control.pause()
                    await reachedFinalization.markComplete()
                }
            }
            await completion.markComplete()
            return snapshot
        }

        while await !reachedFinalization.isComplete {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(await control.currentState == .paused)
        #expect(await completion.isComplete == false)

        await control.resume()
        let snapshot = try await task.value
        #expect(snapshot.fileCount == 4_200)
        #expect(await completion.isComplete)
    }

    @Test("Bounded parallel and single-worker scans produce equivalent metadata")
    func boundedParallelEquivalence() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for directoryIndex in 0..<8 {
            let directory = root.appendingPathComponent("Branch-\(directoryIndex)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: UInt8(directoryIndex), count: 1_024 + directoryIndex).write(
                to: directory.appendingPathComponent("payload.dat")
            )
        }

        let serial = try await FileScanner(concurrentDirectoryLimit: 1).scan(root: root)
        let parallel = try await FileScanner(concurrentDirectoryLimit: 8).scan(root: root)
        let serialMetadata = Dictionary(
            uniqueKeysWithValues: serial.entries.map {
                ($0.path, [$0.logicalSize, $0.allocatedSize, Int64($0.descendantFileCount)])
            }
        )
        let parallelMetadata = Dictionary(
            uniqueKeysWithValues: parallel.entries.map {
                ($0.path, [$0.logicalSize, $0.allocatedSize, Int64($0.descendantFileCount)])
            }
        )

        #expect(parallelMetadata == serialMetadata)
        #expect(parallel.totalSize == serial.totalSize)
        #expect(parallel.fileCount == serial.fileCount)
    }

    @Test("Cancelling a paused worker group releases every waiter")
    func cancelPausedScan() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for directoryIndex in 0..<16 {
            let directory = root.appendingPathComponent("Branch-\(directoryIndex)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 9, count: 512).write(
                to: directory.appendingPathComponent("payload.dat")
            )
        }

        let control = ScanControl()
        await control.pause()
        let task = Task {
            try await FileScanner(concurrentDirectoryLimit: 8).scan(
                root: root,
                control: control
            )
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await control.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}

@Suite("Scan control")
struct ScanControlTests {
    @Test("Active elapsed time excludes paused intervals")
    func activeElapsedExcludesPause() async throws {
        let control = ScanControl()
        let start = ContinuousClock.now
        await control.pause()
        try await Task.sleep(for: .milliseconds(40))
        let firstPausedSample = await control.activeElapsed(since: start)
        try await Task.sleep(for: .milliseconds(80))
        let secondPausedSample = await control.activeElapsed(since: start)
        await control.resume()
        try await Task.sleep(for: .milliseconds(20))
        let afterResume = await control.activeElapsed(since: start)

        // Scheduling before pause() reaches the actor is legitimately active
        // time and can be substantial on a loaded CI runner. The invariant is
        // that active time does not advance while paused, then advances again
        // after resume.
        #expect(abs(secondPausedSample - firstPausedSample) < 0.005)
        #expect(afterResume - secondPausedSample >= 0.015)
    }
}

@Suite("Snapshot persistence")
struct SnapshotStoreTests {
    @Test("SQLite snapshots round-trip and summarize")
    func roundTrip() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(directory: directory)
        let snapshot = ScanSnapshot.demo()

        let saved = try await store.save(snapshot)
        let loaded = try await store.load(id: snapshot.id)
        let summaries = try await store.summaries()

        #expect(loaded == snapshot)
        #expect(saved.totalSize == snapshot.totalSize)
        #expect(saved.storageBytes > 0)
        #expect(summaries.map(\.id) == [snapshot.id])

        try FileManager.default.removeItem(
            at: directory
                .appendingPathComponent(snapshot.id.uuidString)
                .appendingPathExtension("reliefsummary")
        )
        let rebuiltSummaries = try await store.summaries()
        #expect(rebuiltSummaries.first?.availability == .ready)
        #expect(rebuiltSummaries.first?.totalSize == snapshot.totalSize)

        try await store.delete(id: snapshot.id)
        #expect(try await store.summaries().isEmpty)
    }

    @Test("Oversized legacy snapshots never decode during summary listing")
    func oversizedLegacySnapshotRequiresRescan() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(directory: directory, legacyMigrationByteLimit: 1)
        let snapshot = ScanSnapshot.demo()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(snapshot).write(
            to: directory
                .appendingPathComponent(snapshot.id.uuidString)
                .appendingPathExtension("reliefscan")
        )

        let summaries = try await store.summaries()
        #expect(summaries.count == 1)
        #expect(summaries[0].availability == .requiresRescan)
        await #expect(throws: ReliefError.self) {
            try await store.load(id: snapshot.id)
        }
    }

    @Test("Large SQLite snapshots report bounded save and load progress")
    func multiChunkSnapshot() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(directory: directory)
        let root = "/Users/test"
        let files = (0..<8_300).map { index in
            FileEntry(
                path: "\(root)/File-\(index).bin",
                logicalSize: Int64(index + 1),
                allocatedSize: Int64(index + 1),
                descendantFileCount: 1,
                category: .other
            )
        }
        let total = files.reduce(Int64(0)) { $0 + $1.effectiveSize }
        let rootEntry = FileEntry(
            path: root,
            isDirectory: true,
            logicalSize: total,
            allocatedSize: total,
            descendantFileCount: files.count,
            category: .other
        )
        let snapshot = ScanSnapshot(
            rootPath: root,
            startedAt: .now,
            finishedAt: .now,
            options: ScanOptions(),
            entries: [rootEntry] + files
        )

        let saveProgress = ProgressCapture<SnapshotSaveProgress>()
        _ = try await store.save(snapshot) { progress in
            await saveProgress.append(progress)
        }
        let loadProgress = ProgressCapture<SnapshotLoadProgress>()
        #expect(try await store.load(id: snapshot.id) { progress in
            await loadProgress.append(progress)
        } == snapshot)
        #expect(await saveProgress.last?.fractionCompleted == 1)
        #expect(await loadProgress.last?.fractionCompleted == 1)
    }

    @Test("Disk-backed indexes answer hierarchy and analysis queries")
    func diskBackedIndex() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshot = ScanSnapshot.demo(now: now)
        let index = DiskSnapshotIndex(
            url: directory.appendingPathComponent("snapshot.sqlite")
        )

        let bytes = try await index.build(from: snapshot)
        let metadata = try await index.metadata()

        #expect(bytes > 0)
        #expect(metadata.id == snapshot.id)
        #expect(metadata.entryCount == snapshot.entries.count)
        #expect(try await index.children(of: snapshot.rootPath).count == 5)
        #expect(try await index.search(
            "xcode",
            scopePath: snapshot.rootPath
        ).map(\.name) == ["Xcode.xip"])
        #expect(try await index.categorySummaries(
            under: snapshot.rootPath
        ).first?.category == .movie)
        #expect(try await index.categorySummaries(
            under: snapshot.rootPath,
            activityPeriod: .overAYear,
            now: now
        ).map(\.category) == [.movie])
        #expect(try await index.ageBuckets(
            under: snapshot.rootPath,
            now: now
        ) == ScanAnalyzer().ageBuckets(in: snapshot, now: now))
        #expect(try await index.ageBuckets(
            under: snapshot.rootPath,
            category: .archive,
            now: now
        ).first(where: { $0.period == .oneToSixMonths })?.size == 17_000_000_000)
        #expect(try await index.largestFiles(limit: 1).first?.name == "Archive.mov")
        let expectedOverview = ScanOverview(
            index: ScanIndex.make(for: snapshot, now: snapshot.finishedAt)
        )
        #expect(try await index.overview() == expectedOverview)
        let cleanupRule = CleanupRule(
            name: "Old archives",
            roots: [FileLocation(path: "\(snapshot.rootPath)/Downloads")],
            filter: CleanupFilter(
                minimumSize: 1_000_000,
                olderThanDays: 30,
                categories: [.archive],
                includeHidden: true
            )
        )
        #expect(try await index.cleanupCandidates(
            for: cleanupRule,
            now: now
        ).map(\.name) == ["Xcode.xip", "Install.dmg"])
    }

    @Test("Rules and cleanup history persist atomically")
    func ruleStoreRoundTrip() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RuleStore(directory: directory)
        let rule = CleanupRule(
            name: "Archives",
            roots: [FileLocation(path: "/Users/test/Downloads")],
            filter: CleanupFilter(olderThanDays: 30, extensions: ["zip"]),
            schedule: .daily(hour: 9, minute: 30)
        )
        try await store.saveRules([rule])
        #expect(try await store.loadRules() == [rule])

        let run = CleanupRun(
            ruleID: rule.id,
            ruleName: rule.name,
            startedAt: .now,
            finishedAt: .now,
            status: .previewed,
            matchedItems: 3,
            processedItems: 0,
            reclaimedBytes: 42,
            messages: []
        )
        try await store.appendHistory(run)
        #expect(try await store.loadHistory().first?.id == run.id)
    }

    @Test("Authorized scan roots persist and replace bookmarks by path")
    func scanRootsRoundTrip() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ScanRootStore(fileURL: directory.appendingPathComponent("roots.json"))
        let path = "/Users/test/Documents"

        try await store.save(FileLocation(path: path, bookmark: Data([1, 2, 3])))
        try await store.save(FileLocation(path: path, bookmark: Data([4, 5, 6])))

        let locations = try await store.locations()
        #expect(locations.count == 1)
        #expect(locations.first?.bookmark == Data([4, 5, 6]))
        #expect(try await store.location(for: path)?.path == path)
    }
}

@Suite("System access")
struct SystemAccessTests {
    @Test("Permission-denied scan issues are classified")
    func permissionIssueClassification() {
        #expect(ScanIssue(
            path: "/Users/test/Library/Mail",
            message: "The file couldn’t be opened. [NSCocoaErrorDomain 257]"
        ).isPermissionDenied)
        #expect(ScanIssue(
            path: "/private",
            message: "Operation not permitted [NSPOSIXErrorDomain 1]"
        ).isPermissionDenied)
        #expect(!ScanIssue(path: "/tmp/file", message: "No such file").isPermissionDenied)
    }
}

@Suite("Scan analysis")
struct ScanAnalyzerTests {
    @Test("Children, search, kinds, ages, and stale files are deterministic")
    func analysis() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshot = ScanSnapshot.demo(now: now)
        let analyzer = ScanAnalyzer()

        #expect(analyzer.children(of: snapshot.rootPath, in: snapshot).count == 5)
        #expect(analyzer.search("xcode", in: snapshot).map(\.name) == ["Xcode.xip"])
        #expect(analyzer.search("", in: snapshot, category: .archive).count == 2)
        #expect(analyzer.search(
            "",
            in: snapshot,
            category: .movie,
            limit: 2
        ).map(\.name) == ["Archive.mov", "Launch.mp4"])
        #expect(analyzer.search(
            "",
            in: snapshot,
            category: .archive,
            scopePath: "\(snapshot.rootPath)/Downloads"
        ).count == 2)
        #expect(analyzer.search(
            "",
            in: snapshot,
            category: .movie,
            scopePath: "\(snapshot.rootPath)/Downloads"
        ).isEmpty)
        #expect(analyzer.categorySummaries(in: snapshot).first?.category == .movie)
        #expect(analyzer.categorySummaries(
            in: snapshot,
            under: "\(snapshot.rootPath)/Downloads"
        ).map(\.category) == [.archive])
        #expect(analyzer.ageBuckets(in: snapshot, now: now).reduce(0) { $0 + $1.fileCount } == 5)
        #expect(analyzer.search(
            "",
            in: snapshot,
            activityPeriod: .overAYear,
            scopePath: "\(snapshot.rootPath)/Movies",
            now: now
        ).map(\.name) == ["Archive.mov"])
        #expect(analyzer.staleFiles(in: snapshot, olderThanDays: 60, now: now).count == 3)
        #expect(analyzer.largestFiles(in: snapshot, limit: 1).first?.name == "Archive.mov")
    }

    @Test("Scan index performs bounded deterministic overview work")
    func scanIndex() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshot = ScanSnapshot.demo(now: now)
        let index = ScanIndex.make(
            for: snapshot,
            now: now,
            cleanupLimit: 3,
            largestLimit: 2,
            staleLimit: 2
        )

        #expect(index.children(of: snapshot.rootPath, in: snapshot).count == 5)
        #expect(index.cleanupEntries.count == 3)
        #expect(index.largestFiles.map(\.name) == ["Archive.mov", "Launch.mp4"])
        #expect(index.staleLargeFiles == ScanAnalyzer().staleFiles(
            in: snapshot,
            olderThanDays: 180,
            minimumSize: 100_000_000,
            now: now,
            limit: 2
        ))
        #expect(index.categorySummaries.first?.category == .movie)
        #expect(index.ageBuckets == ScanAnalyzer().ageBuckets(in: snapshot, now: now))
    }
}

@Suite("Duplicate analysis")
struct DuplicateFinderTests {
    @Test("Quick and full hashes only report byte-identical files")
    func duplicates() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repeated = Data(repeating: 7, count: 1_200_000)
        let first = root.appendingPathComponent("first.bin")
        let second = root.appendingPathComponent("second.bin")
        let different = root.appendingPathComponent("different.bin")
        try repeated.write(to: first)
        try repeated.write(to: second)
        try Data(repeating: 8, count: repeated.count).write(to: different)
        let entries = [first, second, different].map {
            FileEntry(path: $0.path, logicalSize: Int64(repeated.count))
        }

        let groups = await DuplicateFinder().findDuplicates(in: entries, minimumSize: 1)

        #expect(groups.count == 1)
        #expect(Set(groups[0].paths) == Set([first.path, second.path]))
        #expect(groups[0].reclaimableSize == Int64(repeated.count))
    }
}

@Suite("Cleanup matching and safety")
struct CleanupPolicyTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test("Granular filters compose")
    func composedFilters() {
        let entry = FileEntry(
            path: "/Users/test/Downloads/Archive-2024.ZIP",
            isHidden: false,
            logicalSize: 600_000_000,
            modifiedAt: now.addingTimeInterval(-90 * 86_400),
            category: .archive
        )
        let filter = CleanupFilter(
            minimumSize: 500_000_000,
            maximumSize: 700_000_000,
            olderThanDays: 30,
            extensions: ["zip"],
            categories: [.archive],
            nameContains: "archive",
            pathContains: "Downloads",
            regularExpression: #"Archive-\d{4}"#
        )
        #expect(RuleMatcher().matches(entry, filter: filter, now: now))

        var rejected = filter
        rejected.minimumSize = 700_000_000
        #expect(!RuleMatcher().matches(entry, filter: rejected, now: now))
    }

    @Test("Rule limits cap item count and bytes")
    func limits() {
        let root = "/Users/test/Downloads"
        let entries = (1...5).map { index in
            FileEntry(path: "\(root)/\(index).bin", logicalSize: 100)
        }
        let rootEntry = FileEntry(
            path: root,
            isDirectory: true,
            logicalSize: 500,
            descendantFileCount: 5,
            category: .folder
        )
        let snapshot = ScanSnapshot(
            rootPath: root,
            startedAt: now,
            finishedAt: now,
            options: ScanOptions(),
            entries: [rootEntry] + entries
        )
        let rule = CleanupRule(
            name: "Bounded",
            roots: [FileLocation(path: root)],
            filter: CleanupFilter(),
            limits: CleanupLimits(maximumItems: 3, maximumBytes: 250)
        )
        let candidates = CleanupEngine().candidates(for: rule, in: snapshot, now: now)
        #expect(candidates.count == 2)
        #expect(candidates.reduce(0) { $0 + $1.effectiveSize } == 200)
    }

    @Test("Protected and out-of-root paths are rejected")
    func safetyBoundary() throws {
        let engine = CleanupEngine()
        #expect(throws: ReliefError.self) {
            try engine.validate(
                entry: FileEntry(path: "/System/Library/example", logicalSize: 1),
                roots: [FileLocation(path: "/")]
            )
        }
        #expect(throws: ReliefError.self) {
            try engine.validate(
                entry: FileEntry(path: "/Users/other/file", logicalSize: 1),
                roots: [FileLocation(path: "/Users/test")]
            )
        }
        try engine.validate(
            entry: FileEntry(path: "/Users/test/Downloads/file", logicalSize: 1),
            roots: [FileLocation(path: "/Users/test/Downloads")]
        )
    }

    @Test("Review-only execution never mutates files")
    func reviewOnly() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("keep.txt")
        try Data([1, 2, 3]).write(to: file)
        let rule = CleanupRule(
            name: "Review",
            roots: [FileLocation(path: root.path)],
            filter: CleanupFilter(),
            action: .reviewOnly
        )
        let run = CleanupEngine().execute(
            rule: rule,
            candidates: [FileEntry(path: file.path, logicalSize: 3)]
        )
        #expect(run.status == .previewed)
        #expect(run.processedItems == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite("Scheduling")
struct ScheduleTests {
    @Test("Daily and interval next runs are stable")
    func nextRuns() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let basis = try #require(calendar.date(from: DateComponents(year: 2026, month: 7, day: 26, hour: 10, minute: 15)))
        let evaluator = RuleScheduleEvaluator()

        let daily = try #require(evaluator.nextRun(after: basis, schedule: .daily(hour: 11, minute: 30), calendar: calendar))
        #expect(calendar.dateComponents([.hour, .minute], from: daily) == DateComponents(hour: 11, minute: 30))
        #expect(evaluator.nextRun(after: basis, schedule: .interval(minutes: 45), calendar: calendar) == basis.addingTimeInterval(2_700))
        #expect(evaluator.nextRun(after: basis, schedule: .manual, calendar: calendar) == nil)
    }

    @Test("Due evaluation respects enablement and last run")
    func due() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var rule = CleanupRule(
            name: "Hourly",
            roots: [FileLocation(path: "/Users/test")],
            filter: CleanupFilter(),
            schedule: .interval(minutes: 60),
            createdAt: now.addingTimeInterval(-3_601)
        )
        #expect(RuleScheduleEvaluator().isDue(rule, now: now))
        rule.lastRunAt = now.addingTimeInterval(-30)
        #expect(!RuleScheduleEvaluator().isDue(rule, now: now))
        rule.isEnabled = false
        #expect(!RuleScheduleEvaluator().isDue(rule, now: now))
    }
}

private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ReliefTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private actor CompletionFlag {
    private(set) var isComplete = false

    func markComplete() {
        isComplete = true
    }
}

private actor ProgressCapture<Value: Sendable> {
    private(set) var values: [Value] = []

    var last: Value? {
        values.last
    }

    func append(_ value: Value) {
        values.append(value)
    }
}
