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
    @Test("SQLite snapshots publish and summarize")
    func publishAndSummarize() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(directory: directory)
        let snapshot = makeDemoSnapshot()

        let saved = try await store.save(snapshot)
        let index = try await store.index(id: snapshot.id)
        let metadata = try await index.metadata()
        let summaries = try await store.summaries()

        #expect(metadata.id == snapshot.id)
        #expect(metadata.entryCount == snapshot.entries.count)
        #expect(try await index.directory(at: snapshot.rootPath)?.name == "Macintosh HD")
        #expect(try await index.directory(
            at: "\(snapshot.rootPath)/Downloads"
        )?.isDirectory == true)
        #expect(try await index.directory(
            at: "\(snapshot.rootPath)/Missing"
        ) == nil)
        #expect(try await index.children(of: snapshot.rootPath).count == 5)
        #expect(saved.totalSize == snapshot.totalSize)
        #expect(saved.storageBytes > 0)
        #expect(summaries.map(\.id) == [snapshot.id])
        #expect(summaries.first?.totalSize == snapshot.totalSize)

        try await store.delete(id: snapshot.id)
        #expect(try await store.summaries().isEmpty)
    }

    @Test("Corrupt snapshot files fail closed")
    func corruptSnapshotFailsClosed() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let badURL = directory.appendingPathComponent("\(UUID().uuidString).reliefscan")
        try Data("not-a-sqlite-db".utf8).write(to: badURL)

        let index = DiskSnapshotIndex(url: badURL)
        await #expect(throws: Error.self) {
            _ = try await index.metadata()
        }
    }

    @Test("Large SQLite snapshots report bounded save progress")
    func largeSnapshot() async throws {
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
        let index = try await store.index(id: snapshot.id)
        #expect(await saveProgress.last?.fractionCompleted == 1)
        #expect(try await index.metadata().entryCount == snapshot.entries.count)
        #expect(try await index.children(of: root).count == files.count)
    }

    @Test("Disk-backed indexes answer hierarchy and analysis queries")
    func diskBackedIndex() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshot = makeDemoSnapshot(now: now)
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
        #expect(try await index.search(
            "",
            scopePath: snapshot.rootPath,
            category: .archive
        ).count == 2)
        #expect(try await index.search(
            "",
            scopePath: "\(snapshot.rootPath)/Downloads",
            category: .movie
        ).isEmpty)
        #expect(try await index.search(
            "",
            scopePath: "\(snapshot.rootPath)/Movies",
            activityPeriod: .overAYear,
            now: now
        ).map(\.name) == ["Archive.mov"])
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
        ).reduce(0) { $0 + $1.fileCount } == 5)
        #expect(try await index.ageBuckets(
            under: snapshot.rootPath,
            category: .archive,
            now: now
        ).first(where: { $0.period == .oneToSixMonths })?.size == 17_000_000_000)
        #expect(try await index.largestFiles(limit: 1).first?.name == "Archive.mov")
        let overview = try await index.overview()
        #expect(overview.categorySummaries.map(\.category) == [.movie, .archive])
        #expect(overview.ageBuckets.reduce(0) { $0 + $1.fileCount } == 5)
        #expect(overview.largestFiles.first?.name == "Archive.mov")
        #expect(overview.staleLargeFiles.map(\.name) == ["Archive.mov"])
        #expect(overview.cleanupEntries.count == 5)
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

    @Test("Deep multi-level directory trees drill down without self-references")
    func deepMultiLevelNavigation() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storeDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        let levels = ["level1", "level2", "level3", "level4", "level5", "level6", "level7", "level8"]
        var current = root
        var expectedPaths = [root.standardizedFileURL.path]
        for (offset, name) in levels.enumerated() {
            current = current.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
            expectedPaths.append(current.standardizedFileURL.path)
            let marker = current.appendingPathComponent("file-\(offset).txt")
            try Data(repeating: UInt8(offset + 1), count: 4_096 * (offset + 1)).write(to: marker)
        }

        let snapshot = try await FileScanner().scan(root: root)
        let store = SnapshotStore(directory: storeDirectory)
        _ = try await store.save(snapshot)
        let index = try await store.index(id: snapshot.id)

        for depth in 0..<(expectedPaths.count - 1) {
            let folderPath = expectedPaths[depth]
            let nextFolderPath = expectedPaths[depth + 1]

            let directory = try #require(try await index.directory(at: folderPath))
            #expect(directory.path == folderPath)
            #expect(directory.isDirectory)

            let children = try await index.children(of: folderPath)
            #expect(!children.contains { $0.path == folderPath })
            #expect(children.contains { $0.path == nextFolderPath && $0.isDirectory })

            // Trailing slashes standardize to the same directory scope.
            let childrenWithTrailingSlash = try await index.children(of: folderPath + "/")
            #expect(childrenWithTrailingSlash.map(\.path) == children.map(\.path))
        }

        let deepestPath = try #require(expectedPaths.last)
        let leafChildren = try await index.children(of: deepestPath)
        #expect(leafChildren.map(\.name) == ["file-7.txt"])
        #expect(!leafChildren.contains { $0.path == deepestPath })

        let deepCategories = try await index.categorySummaries(under: expectedPaths[4])
        #expect(deepCategories.reduce(0) { $0 + $1.fileCount } == 5)
        let deepSearch = try await index.search("file-7", scopePath: expectedPaths[2])
        #expect(deepSearch.map(\.name) == ["file-7.txt"])
    }

    @Test("Startup-volume hierarchy drills cleanly through /Users/<name> descendants")
    func startupVolumeUsersDrillDown() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        let entries = [
            FileEntry(path: "/", name: "/", isDirectory: true, logicalSize: 600, allocatedSize: 600, descendantFileCount: 3, modifiedAt: now, category: .other),
            FileEntry(path: "/Users", name: "Users", isDirectory: true, logicalSize: 600, allocatedSize: 600, descendantFileCount: 3, modifiedAt: now, category: .other),
            FileEntry(path: "/Users/alice", name: "alice", isDirectory: true, logicalSize: 550, allocatedSize: 550, descendantFileCount: 2, modifiedAt: now, category: .code),
            FileEntry(path: "/Users/Shared", name: "Shared", isDirectory: true, logicalSize: 50, allocatedSize: 50, descendantFileCount: 1, modifiedAt: now, category: .document),
            FileEntry(path: "/Users/Shared/readme.txt", name: "readme.txt", isDirectory: false, logicalSize: 50, allocatedSize: 50, descendantFileCount: 1, modifiedAt: now, category: .document),
            FileEntry(path: "/Users/alice/Documents", name: "Documents", isDirectory: true, logicalSize: 400, allocatedSize: 400, descendantFileCount: 1, modifiedAt: now, category: .code),
            FileEntry(path: "/Users/alice/Library", name: "Library", isDirectory: true, logicalSize: 150, allocatedSize: 150, descendantFileCount: 1, modifiedAt: now, category: .other),
            FileEntry(path: "/Users/alice/Documents/Projects", name: "Projects", isDirectory: true, logicalSize: 400, allocatedSize: 400, descendantFileCount: 1, modifiedAt: now, category: .code),
            FileEntry(path: "/Users/alice/Documents/Projects/app.swift", name: "app.swift", isDirectory: false, logicalSize: 400, allocatedSize: 400, descendantFileCount: 1, modifiedAt: now, category: .code),
            FileEntry(path: "/Users/alice/Library/cache.dat", name: "cache.dat", isDirectory: false, logicalSize: 150, allocatedSize: 150, descendantFileCount: 1, modifiedAt: now, category: .other),
        ]
        let snapshot = ScanSnapshot(
            rootPath: "/",
            volumeName: "Macintosh HD",
            startedAt: now.addingTimeInterval(-10),
            finishedAt: now,
            options: ScanOptions(),
            entries: entries
        )

        let index = DiskSnapshotIndex(url: directory.appendingPathComponent("startup.reliefscan"))
        try await index.build(from: snapshot)

        let rootChildren = try await index.children(of: "/")
        #expect(rootChildren.map(\.path) == ["/Users"])

        let usersChildren = try await index.children(of: "/Users")
        #expect(usersChildren.map(\.path) == ["/Users/alice", "/Users/Shared"])

        let aliceChildren = try await index.children(of: "/Users/alice")
        #expect(aliceChildren.map(\.path) == ["/Users/alice/Documents", "/Users/alice/Library"])
        #expect(!aliceChildren.contains { $0.path == "/Users/alice" })

        let projectsChildren = try await index.children(of: "/Users/alice/Documents/Projects")
        #expect(projectsChildren.map(\.path) == ["/Users/alice/Documents/Projects/app.swift"])

        let aliceCategories = try await index.categorySummaries(under: "/Users/alice")
        #expect(aliceCategories.map(\.category) == [.code, .other])
        #expect(aliceCategories.first?.size == 400)
    }

    @Test("Directory navigation runs concurrently with interruptible subtree analysis")
    func concurrentNavigationAndInterruptibleAnalysis() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        var entries: [FileEntry] = []
        var totalSize: Int64 = 0
        var totalFiles = 0
        let folderCount = 20
        let filesPerFolder = 250

        for folderIndex in 0..<folderCount {
            let folderPath = "/Users/alice/Folder-\(folderIndex)"
            var folderSize: Int64 = 0
            for fileIndex in 0..<filesPerFolder {
                let size = Int64((fileIndex + 1) * 1_024)
                folderSize += size
                totalSize += size
                totalFiles += 1
                entries.append(
                    FileEntry(
                        path: "\(folderPath)/item-\(fileIndex).bin",
                        name: "item-\(fileIndex).bin",
                        isDirectory: false,
                        logicalSize: size,
                        allocatedSize: size,
                        descendantFileCount: 1,
                        modifiedAt: now.addingTimeInterval(-Double(fileIndex) * 86_400),
                        category: fileIndex.isMultiple(of: 2) ? .code : .other
                    )
                )
            }
            entries.append(
                FileEntry(
                    path: folderPath,
                    name: "Folder-\(folderIndex)",
                    isDirectory: true,
                    logicalSize: folderSize,
                    allocatedSize: folderSize,
                    descendantFileCount: filesPerFolder,
                    modifiedAt: now,
                    category: .other
                )
            )
        }
        let headerEntries = [
            FileEntry(path: "/", name: "/", isDirectory: true, logicalSize: totalSize, allocatedSize: totalSize, descendantFileCount: totalFiles, modifiedAt: now, category: .other),
            FileEntry(path: "/Users", name: "Users", isDirectory: true, logicalSize: totalSize, allocatedSize: totalSize, descendantFileCount: totalFiles, modifiedAt: now, category: .other),
            FileEntry(path: "/Users/alice", name: "alice", isDirectory: true, logicalSize: totalSize, allocatedSize: totalSize, descendantFileCount: totalFiles, modifiedAt: now, category: .other),
        ]
        let snapshot = ScanSnapshot(
            rootPath: "/",
            volumeName: "Macintosh HD",
            startedAt: now.addingTimeInterval(-5),
            finishedAt: now,
            options: ScanOptions(),
            entries: headerEntries + entries
        )

        let index = DiskSnapshotIndex(url: directory.appendingPathComponent("concurrent.reliefscan"))
        try await index.build(from: snapshot)

        let heavyTask = Task {
            try await index.categorySummaries(under: "/Users/alice")
        }
        let bucketsTask = Task {
            try await index.ageBuckets(under: "/Users/alice", now: now)
        }
        let aliceChildren = try await index.children(of: "/Users/alice")
        let folderZeroChildren = try await index.children(of: "/Users/alice/Folder-0")
        #expect(aliceChildren.count == folderCount)
        #expect(folderZeroChildren.count == filesPerFolder)

        let categories = try await heavyTask.value
        let buckets = try await bucketsTask.value
        #expect(categories.reduce(0) { $0 + $1.fileCount } == totalFiles)
        #expect(buckets.reduce(0) { $0 + $1.fileCount } == totalFiles)

        let cancelledTask = Task {
            try await index.search("item", scopePath: "/Users/alice")
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
        } catch is CancellationError {
            // Expected when cancellation interrupts or preempts the query.
        }
        #expect(try await index.children(of: "/Users/alice/Folder-1").count == filesPerFolder)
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

    @Test("Cleanup skips files whose size changed since scan and rejects directories")
    func revalidatesLiveFilesBeforeTrash() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("changed.bin")
        let folder = root.appendingPathComponent("subfolder", isDirectory: true)
        try Data([1, 2, 3, 4]).write(to: file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let rule = CleanupRule(
            name: "Revalidate",
            roots: [FileLocation(path: root.path)],
            filter: CleanupFilter(),
            action: .moveToTrash
        )
        let staleEntry = FileEntry(path: file.path, logicalSize: 100)
        let folderEntry = FileEntry(path: folder.path, isDirectory: true, logicalSize: 0)
        let run = CleanupEngine().execute(rule: rule, candidates: [staleEntry, folderEntry])

        #expect(run.status == .failed)
        #expect(run.processedItems == 0)
        #expect(run.messages.count == 2)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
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

private func makeDemoSnapshot(now: Date = .now) -> ScanSnapshot {
    let root = "/Users/demo"
    let files: [FileEntry] = [
        FileEntry(path: "\(root)/Movies", isDirectory: true, logicalSize: 76_000_000_000, allocatedSize: 76_000_000_000, descendantFileCount: 3, category: .folder),
        FileEntry(path: "\(root)/Movies/Archive.mov", logicalSize: 42_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 400), category: .movie),
        FileEntry(path: "\(root)/Movies/Launch.mp4", logicalSize: 25_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 12), category: .movie),
        FileEntry(path: "\(root)/Movies/Capture.mov", logicalSize: 9_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 3), category: .movie),
        FileEntry(path: "\(root)/Developer", isDirectory: true, logicalSize: 51_000_000_000, allocatedSize: 51_000_000_000, descendantFileCount: 8_420, category: .folder),
        FileEntry(path: "\(root)/Developer/DerivedData", isDirectory: true, logicalSize: 31_000_000_000, allocatedSize: 31_000_000_000, descendantFileCount: 5_280, modifiedAt: now.addingTimeInterval(-86_400 * 5), category: .folder),
        FileEntry(path: "\(root)/Developer/node_modules", isDirectory: true, logicalSize: 20_000_000_000, allocatedSize: 20_000_000_000, descendantFileCount: 3_140, modifiedAt: now.addingTimeInterval(-86_400 * 40), category: .folder),
        FileEntry(path: "\(root)/Photos", isDirectory: true, logicalSize: 33_000_000_000, allocatedSize: 33_000_000_000, descendantFileCount: 1_240, category: .folder),
        FileEntry(path: "\(root)/Documents", isDirectory: true, logicalSize: 8_000_000_000, allocatedSize: 8_000_000_000, descendantFileCount: 620, category: .folder),
        FileEntry(path: "\(root)/Downloads", isDirectory: true, logicalSize: 17_000_000_000, allocatedSize: 17_000_000_000, descendantFileCount: 206, category: .folder),
        FileEntry(path: "\(root)/Downloads/Xcode.xip", logicalSize: 12_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 90), category: .archive),
        FileEntry(path: "\(root)/Downloads/Install.dmg", logicalSize: 5_000_000_000, modifiedAt: now.addingTimeInterval(-86_400 * 65), category: .archive)
    ]
    let total = files.filter { $0.parentPath == root }.reduce(0) { $0 + $1.effectiveSize }
    let rootEntry = FileEntry(
        path: root,
        name: "Macintosh HD",
        isDirectory: true,
        logicalSize: total,
        allocatedSize: total,
        descendantFileCount: 10_489,
        category: .folder
    )
    return ScanSnapshot(
        rootPath: root,
        volumeName: "Macintosh HD",
        startedAt: now.addingTimeInterval(-4.8),
        finishedAt: now,
        options: ScanOptions(),
        entries: [rootEntry] + files
    )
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
