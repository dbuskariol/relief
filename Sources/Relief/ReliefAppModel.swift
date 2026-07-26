import AppKit
import Foundation
import Observation
import ReliefCore
import ServiceManagement

enum AppSection: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case scan = "Scan"
    case explore = "Explore"
    case insights = "Insights"
    case cleanup = "Cleanup"
    case automations = "Automations"
    case history = "History"
    case settings = "Settings"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.50percent"
        case .scan: "viewfinder"
        case .explore: "square.grid.3x3.fill"
        case .insights: "sparkles.rectangle.stack"
        case .cleanup: "eraser.line.dashed.fill"
        case .automations: "clock.badge.checkmark"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

enum ExploreViewMode: String, CaseIterable, Identifiable {
    case treemap = "Treemap"
    case list = "List"
    case types = "Types"
    case activity = "Activity"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .treemap: "square.grid.3x3.fill"
        case .list: "list.bullet"
        case .types: "chart.bar.xaxis"
        case .activity: "clock.arrow.circlepath"
        }
    }
}

enum ReliefSettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case scanning = "Scanning"
    case permissions = "Permissions"
    case updates = "Updates"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .scanning: "viewfinder"
        case .permissions: "lock.shield"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Choose how Relief behaves and manages scheduled work."
        case .scanning: "Tune metadata traversal and saved scan behavior."
        case .permissions: "Review the macOS access required for complete volume scans."
        case .updates: "Keep Relief current through signed, verified updates."
        }
    }
}

enum ScanLifecycleState: Equatable {
    case idle
    case running
    case paused
    case cancelling
}

struct PendingCleanup: Identifiable {
    var id = UUID()
    var rule: CleanupRule
    var candidates: [FileEntry]
}

struct VolumeSummary: Identifiable {
    var id: URL { url }
    var url: URL
    var name: String
    var total: Int64
    var available: Int64
    var isInternal: Bool

    var used: Int64 { max(total - available, 0) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

private struct SnapshotComputedState: Sendable {
    var index: ScanIndex
    var cleanupEntriesByID: [UUID: FileEntry]

    static let empty = SnapshotComputedState(index: .empty, cleanupEntriesByID: [:])

    static func make(for snapshot: ScanSnapshot, now: Date = .now) -> SnapshotComputedState {
        let index = ScanIndex.make(for: snapshot, now: now)
        return SnapshotComputedState(
            index: index,
            cleanupEntriesByID: Dictionary(
                uniqueKeysWithValues: index.cleanupEntries.map { ($0.id, $0) }
            )
        )
    }
}

private struct ScopeComputedState: Sendable {
    var categorySummaries: [CategorySummary]
    var activityBuckets: [AgeBucket]

    static let empty = ScopeComputedState(categorySummaries: [], activityBuckets: [])

    static func make(
        for snapshot: ScanSnapshot,
        scopePath: String,
        category: FileCategory?,
        activityPeriod: FileActivityPeriod?,
        now: Date = .now
    ) -> ScopeComputedState {
        let periods = FileActivityPeriod.allCases
        var categories: [FileCategory: (size: Int64, count: Int)] = [:]
        var activity = periods.map { AgeBucket(period: $0, size: 0, fileCount: 0) }
        for entry in snapshot.entries where !entry.isDirectory {
            let insideScope = scopePath == "/"
                ? entry.path.hasPrefix("/")
                : entry.path == scopePath || entry.path.hasPrefix(scopePath + "/")
            guard insideScope else { continue }
            let modifiedAt = entry.modifiedAt ?? snapshot.finishedAt
            if activityPeriod == nil || activityPeriod?.contains(modifiedAt, now: now) == true {
                let current = categories[entry.category, default: (0, 0)]
                categories[entry.category] = (
                    current.size + entry.effectiveSize,
                    current.count + 1
                )
            }
            if category == nil || category == entry.category,
               let index = periods.firstIndex(where: { $0.contains(modifiedAt, now: now) }) {
                activity[index].size += entry.effectiveSize
                activity[index].fileCount += 1
            }
        }
        return ScopeComputedState(
            categorySummaries: categories.map { category, value in
                CategorySummary(
                    category: category,
                    size: value.size,
                    fileCount: value.count
                )
            }
            .sorted { $0.size > $1.size },
            activityBuckets: activity
        )
    }
}

private struct DiskPresentationState: Sendable {
    var metadata: ScanMetadata
    var overview: ScanOverview
    var rootEntries: [FileEntry]

    static func load(from index: DiskSnapshotIndex) async throws -> DiskPresentationState {
        let metadata = try await index.metadata()
        async let overview = index.overview()
        async let rootEntries = index.children(of: metadata.rootPath)
        return try await DiskPresentationState(
            metadata: metadata,
            overview: overview,
            rootEntries: rootEntries
        )
    }
}

@MainActor
@Observable
final class ReliefAppModel {
    var selectedSection: AppSection = .dashboard
    var exploreViewMode: ExploreViewMode = .treemap
    var selectedSettingsCategory: ReliefSettingsCategory = .general
    var summaries: [ScanSummary] = []
    var selectedSnapshot: ScanSnapshot?
    var selectedDiskMetadata: ScanMetadata?
    var scanProgress: ScanProgress?
    var scanLifecycle: ScanLifecycleState = .idle
    var fullDiskAccessStatus = FullDiskAccessProbe().check()
    var isLoadingSnapshot = false
    var snapshotLoadStage = "Opening saved scan"
    var snapshotLoadProgress: SnapshotLoadProgress?
    var focusPath: String? {
        didSet {
            guard oldValue != focusPath else { return }
            selectedEntryID = nil
            searchResultLimit = Self.searchResultPageSize
            scheduleVisibleEntries()
            scheduleSearch()
            scheduleScopeAnalysis()
        }
    }
    var searchText = "" {
        didSet {
            searchResultLimit = Self.searchResultPageSize
            scheduleSearch()
        }
    }
    var categoryFilter: FileCategory? {
        didSet {
            selectedEntryID = nil
            searchResultLimit = Self.searchResultPageSize
            scheduleSearch()
        }
    }
    var activityFilter: FileActivityPeriod? {
        didSet {
            selectedEntryID = nil
            searchResultLimit = Self.searchResultPageSize
            scheduleSearch()
        }
    }
    var minimumSizeFilter: Int64 = 0 {
        didSet {
            searchResultLimit = Self.searchResultPageSize
            scheduleSearch()
        }
    }
    var searchResults: [FileEntry] = []
    var searchResultsTruncated = false
    var searchResultLimit = 250
    var isSearching = false
    var scopeCategorySummaries: [CategorySummary] = []
    var scopeActivityBuckets: [AgeBucket] = []
    var isAnalyzingScope = false
    var diskVisibleEntries: [FileEntry] = []
    var diskCategorySummaries: [CategorySummary] = []
    var diskAgeBuckets: [AgeBucket] = []
    var diskLargestFiles: [FileEntry] = []
    var diskStaleLargeFiles: [FileEntry] = []
    var diskCleanupEntries: [FileEntry] = []
    var selectedEntryID: UUID?
    var cleanupSelection: Set<UUID> = []
    var duplicateGroups: [DuplicateGroup] = []
    var isFindingDuplicates = false
    var duplicateProgress = ""
    var rules: [CleanupRule] = []
    var cleanupHistory: [CleanupRun] = []
    var pendingCleanup: PendingCleanup?
    var automationPreview: [FileEntry] = []
    var isPreviewingAutomation = false
    var notice: String?
    var errorMessage: String?
    var volumes: [VolumeSummary] = []
    var scheduledServiceStatus: SMAppService.Status = .notRegistered

    @ObservationIgnored private let snapshotStore = SnapshotStore()
    @ObservationIgnored private let ruleStore = RuleStore()
    @ObservationIgnored private let scanRootStore = ScanRootStore()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanControl: ScanControl?
    @ObservationIgnored private var activeScanID: UUID?
    @ObservationIgnored private var duplicateTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var scopeAnalysisTask: Task<Void, Never>?
    @ObservationIgnored private var navigationTask: Task<Void, Never>?
    @ObservationIgnored private var computedState = SnapshotComputedState.empty
    @ObservationIgnored private var selectedDiskIndex: DiskSnapshotIndex?
    @ObservationIgnored private var diskCleanupEntriesByID: [UUID: FileEntry] = [:]
    @ObservationIgnored private var additionalCleanupEntriesByID: [UUID: FileEntry] = [:]

    init() {
        refreshVolumes()
        refreshSystemAccess()
        scheduledServiceStatus = Self.agentService.status
        Task { await reloadPersistence() }
#if DEBUG
        if CommandLine.arguments.contains("-ReliefDemoQA") {
            installDemoScenario()
        }
#endif
    }

    deinit {
        let control = scanControl
        Task { await control?.cancel() }
        scanTask?.cancel()
        duplicateTask?.cancel()
        loadTask?.cancel()
        previewTask?.cancel()
        searchTask?.cancel()
        scopeAnalysisTask?.cancel()
        navigationTask?.cancel()
    }

    var focus: String {
        focusPath ?? currentScanMetadata?.rootPath ?? ""
    }

    var currentScanMetadata: ScanMetadata? {
        selectedDiskMetadata ?? selectedSnapshot.map { ScanMetadata(snapshot: $0) }
    }

    var hasSelectedScan: Bool {
        currentScanMetadata != nil
    }

    var canLoadMoreSearchResults: Bool {
        searchResultsTruncated && searchResultLimit < Self.maximumVisibleSearchResults
    }

    var isScanning: Bool {
        scanLifecycle != .idle
    }

    var isScanPaused: Bool {
        scanLifecycle == .paused
    }

    var canPauseScan: Bool {
        guard scanLifecycle == .running else { return false }
        return scanProgress?.phase == .mapping || scanProgress?.phase == .finalizing
    }

    var permissionDeniedIssueCount: Int {
        currentScanMetadata?.issues.lazy.filter(\.isPermissionDenied).count ?? 0
    }

    var visibleEntries: [FileEntry] {
        guard hasSelectedScan else { return [] }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || categoryFilter != nil
            || activityFilter != nil
            || minimumSizeFilter > 0 {
            return searchResults
        }
        if selectedDiskIndex != nil {
            return diskVisibleEntries
        }
        guard let snapshot = selectedSnapshot else { return [] }
        return computedState.index.children(of: focus, in: snapshot)
    }

    var selectedEntry: FileEntry? {
        guard
            let selectedEntryID
        else {
            return nil
        }
        return visibleEntries.first { $0.id == selectedEntryID }
            ?? searchResults.first { $0.id == selectedEntryID }
            ?? diskCleanupEntriesByID[selectedEntryID]
            ?? computedState.cleanupEntriesByID[selectedEntryID]
            ?? additionalCleanupEntriesByID[selectedEntryID]
    }

    var categorySummaries: [CategorySummary] {
        selectedDiskIndex == nil ? computedState.index.categorySummaries : diskCategorySummaries
    }

    var ageBuckets: [AgeBucket] {
        selectedDiskIndex == nil ? computedState.index.ageBuckets : diskAgeBuckets
    }

    var largestFiles: [FileEntry] {
        selectedDiskIndex == nil ? computedState.index.largestFiles : diskLargestFiles
    }

    var staleLargeFiles: [FileEntry] {
        selectedDiskIndex == nil ? computedState.index.staleLargeFiles : diskStaleLargeFiles
    }

    var cleanupEntries: [FileEntry] {
        selectedDiskIndex == nil ? computedState.index.cleanupEntries : diskCleanupEntries
    }

    var selectedCleanupEntries: [FileEntry] {
        return cleanupSelection.compactMap { id in
            diskCleanupEntriesByID[id]
                ?? computedState.cleanupEntriesByID[id]
                ?? additionalCleanupEntriesByID[id]
        }
    }

    var totalSelectedCleanupSize: Int64 {
        selectedCleanupEntries.reduce(0) { $0 + $1.effectiveSize }
    }

    func reloadPersistence() async {
        do {
            summaries = try await snapshotStore.summaries()
            rules = try await ruleStore.loadRules()
            cleanupHistory = try await ruleStore.loadHistory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chooseAndScan() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder or volume to scan"
        panel.prompt = "Scan"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let location = FileLocation(
            path: url.standardizedFileURL.path,
            bookmark: try? SecurityScopedBookmark.create(for: url)
        )
        Task {
            try? await scanRootStore.save(location)
        }
        startScan(url: url, bookmark: location.bookmark)
    }

    func startScan(url: URL, bookmark: Data? = nil) {
        let previousTask = scanTask
        let previousControl = scanControl
        previousTask?.cancel()
        Task { await previousControl?.cancel() }

        let scanID = UUID()
        let control = ScanControl()
        activeScanID = scanID
        scanControl = control
        selectedSection = .scan
        scanLifecycle = .running
        scanProgress = ScanProgress(
            currentPath: url.path,
            itemCount: 0,
            totalLogicalSize: 0,
            totalAllocatedSize: 0,
            elapsed: 0
        )
        errorMessage = nil
        let scanner = FileScanner()
        let standardizedRootPath = url.standardizedFileURL.path
        let priorAllocatedSize = summaries.first {
            $0.availability == .ready
                && $0.rootPath == standardizedRootPath
                && $0.totalSize > 0
        }?.totalSize
        scanTask = Task { [weak self] in
            guard let self else { return }
            let scanURL: URL
            if let bookmark,
               let resolved = try? SecurityScopedBookmark.resolve(bookmark) {
                scanURL = resolved.url
                if resolved.isStale,
                   let refreshed = try? SecurityScopedBookmark.create(for: resolved.url) {
                    try? await self.scanRootStore.save(
                        FileLocation(path: resolved.url.path, bookmark: refreshed)
                    )
                }
            } else if let saved = try? await self.scanRootStore.location(for: url.standardizedFileURL.path),
                      let savedBookmark = saved.bookmark,
                      let resolved = try? SecurityScopedBookmark.resolve(savedBookmark) {
                scanURL = resolved.url
            } else {
                scanURL = url
            }
            let didStart = scanURL.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    scanURL.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let defaults = UserDefaults.standard
                let includesHidden = defaults.object(forKey: "scanIncludesHidden") == nil
                    ? true
                    : defaults.bool(forKey: "scanIncludesHidden")
                let scansPackages = defaults.object(forKey: "scanPackages") == nil
                    ? true
                    : defaults.bool(forKey: "scanPackages")
                let snapshot = try await scanner.scan(
                    root: scanURL,
                    options: ScanOptions(
                        includeHidden: includesHidden,
                        scanPackageContents: scansPackages
                    ),
                    control: control,
                    estimatedTotalAllocatedSize: priorAllocatedSize
                ) { progress in
                    await MainActor.run {
                        if self.activeScanID == scanID {
                            self.scanProgress = progress
                        }
                    }
                }
                guard !Task.isCancelled, self.activeScanID == scanID else { return }
                self.scanProgress?.phase = .saving
                self.scanProgress?.currentPath = "Writing the saved scan"
                self.scanProgress?.fractionCompleted = 0
                self.scanProgress?.estimatedTimeRemaining = nil
                let elapsedBeforeSave = self.scanProgress?.elapsed ?? snapshot.duration
                _ = try await self.snapshotStore.save(snapshot) { saveProgress in
                    await MainActor.run {
                        guard self.activeScanID == scanID else { return }
                        self.scanProgress?.phase = .saving
                        self.scanProgress?.currentPath = "Writing the saved scan"
                        self.scanProgress?.fractionCompleted = saveProgress.fractionCompleted
                        self.scanProgress?.estimatedTimeRemaining = saveProgress.estimatedTimeRemaining
                        self.scanProgress?.elapsed = elapsedBeforeSave + saveProgress.elapsed
                    }
                }
                try Task.checkCancellation()
                self.scanProgress?.phase = .indexing
                self.scanProgress?.currentPath = "Preparing Explore views"
                self.scanProgress?.fractionCompleted = 0
                self.scanProgress?.estimatedTimeRemaining = nil
                guard let index = try await self.snapshotStore.diskIndex(id: snapshot.id) else {
                    throw ReliefError.invalidSnapshot
                }
                let presentation = try await DiskPresentationState.load(from: index)
                try Task.checkCancellation()
                self.scanProgress?.fractionCompleted = 1
                self.apply(disk: index, presentation: presentation)
                self.summaries = try await self.snapshotStore.summaries()
                self.finishScan(id: scanID)
                self.selectedSection = .explore
                let accessFailures = snapshot.issues.lazy.filter(\.isPermissionDenied).count
                if accessFailures == 0 {
                    self.notice = "Scanned \(snapshot.fileCount.formatted()) items in \(snapshot.duration.formatted(.number.precision(.fractionLength(1)))) seconds."
                } else if self.fullDiskAccessStatus.hasLikelyFullDiskAccess {
                    self.notice = "Scan finished with \(accessFailures.formatted()) macOS system- or root-protected locations skipped."
                } else {
                    self.notice = "Scan finished with \(accessFailures.formatted()) protected locations skipped. Review Full Disk Access."
                }
            } catch is CancellationError {
                guard self.activeScanID == scanID else { return }
                self.finishScan(id: scanID)
                self.notice = "Scan cancelled."
            } catch {
                guard self.activeScanID == scanID else { return }
                self.finishScan(id: scanID)
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func pauseScan() {
        guard canPauseScan, let scanControl else { return }
        scanLifecycle = .paused
        Task { await scanControl.pause() }
    }

    func resumeScan() {
        guard scanLifecycle == .paused, let scanControl else { return }
        scanLifecycle = .running
        Task { await scanControl.resume() }
    }

    func cancelScan() {
        guard scanLifecycle != .idle else { return }
        scanLifecycle = .cancelling
        let task = scanTask
        let control = scanControl
        // Mark the parent task cancelled immediately. Waking paused workers is
        // cooperative cleanup and must not delay propagation into the group.
        task?.cancel()
        Task {
            await control?.cancel()
        }
    }

    func refreshSystemAccess() {
        fullDiskAccessStatus = FullDiskAccessProbe().check()
        scheduledServiceStatus = Self.agentService.status
    }

    func openFullDiskAccessSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func showSettings(_ category: ReliefSettingsCategory) {
        selectedSettingsCategory = category
        selectedSection = .settings
    }

    func openSnapshot(id: UUID, section: AppSection = .explore) {
        loadTask?.cancel()
        isLoadingSnapshot = true
        snapshotLoadStage = "Opening saved scan"
        snapshotLoadProgress = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let index = try await self.snapshotStore.diskIndex(id: id) {
                    let presentation = try await DiskPresentationState.load(from: index)
                    guard !Task.isCancelled else { return }
                    self.apply(disk: index, presentation: presentation)
                    self.isLoadingSnapshot = false
                    self.snapshotLoadStage = "Opening saved scan"
                    self.snapshotLoadProgress = nil
                    self.selectedSection = section
                    return
                }
                let snapshot = try await self.snapshotStore.load(id: id) { progress in
                    await MainActor.run {
                        guard self.isLoadingSnapshot else { return }
                        self.snapshotLoadProgress = progress
                    }
                }
                guard !Task.isCancelled else { return }
                self.snapshotLoadStage = "Optimizing saved scan once"
                self.snapshotLoadProgress = SnapshotLoadProgress(
                    loadedEntries: 0,
                    totalEntries: snapshot.entries.count
                )
                _ = try await self.snapshotStore.save(snapshot) { progress in
                    await MainActor.run {
                        guard self.isLoadingSnapshot else { return }
                        self.snapshotLoadProgress = SnapshotLoadProgress(
                            loadedEntries: progress.writtenEntries,
                            totalEntries: progress.totalEntries,
                            elapsed: progress.elapsed
                        )
                    }
                }
                guard !Task.isCancelled,
                      let index = try await self.snapshotStore.diskIndex(id: id)
                else {
                    return
                }
                let presentation = try await DiskPresentationState.load(from: index)
                self.apply(disk: index, presentation: presentation)
                self.isLoadingSnapshot = false
                self.snapshotLoadStage = "Opening saved scan"
                self.snapshotLoadProgress = nil
                self.selectedSection = section
            } catch {
                self.isLoadingSnapshot = false
                self.snapshotLoadStage = "Opening saved scan"
                self.snapshotLoadProgress = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func deleteSnapshot(id: UUID) {
        Task {
            do {
                try await snapshotStore.delete(id: id)
                if currentScanMetadata?.id == id {
                    selectedSnapshot = nil
                    selectedDiskMetadata = nil
                    selectedDiskIndex = nil
                    focusPath = nil
                    computedState = .empty
                    resetDiskPresentation()
                    searchResults = []
                    searchResultsTruncated = false
                }
                summaries = try await snapshotStore.summaries()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func navigate(to entry: FileEntry) {
        selectedEntryID = entry.id
        if entry.isDirectory {
            navigate(toPath: entry.path)
        }
    }

    func navigate(toPath path: String) {
        guard let metadata = currentScanMetadata else { return }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized == metadata.rootPath
                || standardized.hasPrefix(metadata.rootPath == "/" ? "/" : metadata.rootPath + "/")
        else {
            return
        }
        searchText = ""
        categoryFilter = nil
        activityFilter = nil
        minimumSizeFilter = 0
        focusPath = standardized
        selectedEntryID = nil
    }

    func navigateUp() {
        guard let metadata = currentScanMetadata, focus != metadata.rootPath else { return }
        let parent = URL(fileURLWithPath: focus).deletingLastPathComponent().path
        navigate(
            toPath: parent.hasPrefix(metadata.rootPath)
                ? parent
                : metadata.rootPath
        )
    }

    func loadMoreSearchResults() {
        guard canLoadMoreSearchResults else { return }
        searchResultLimit = min(
            searchResultLimit + Self.searchResultPageSize,
            Self.maximumVisibleSearchResults
        )
        scheduleSearch()
    }

    func reveal(_ entry: FileEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
    }

    func open(_ entry: FileEntry) {
        NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
    }

    func findDuplicates() {
        guard hasSelectedScan else { return }
        duplicateTask?.cancel()
        isFindingDuplicates = true
        duplicateProgress = "Preparing candidates"
        duplicateTask = Task { [weak self] in
            guard let self else { return }
            let entries: [FileEntry]
            do {
                if let index = self.selectedDiskIndex {
                    entries = try await index.duplicateCandidates()
                } else if let snapshot = self.selectedSnapshot {
                    entries = snapshot.entries
                } else {
                    return
                }
            } catch {
                self.isFindingDuplicates = false
                self.errorMessage = error.localizedDescription
                return
            }
            guard !Task.isCancelled else { return }
            let result = await DuplicateFinder().findDuplicates(in: entries) { completed, total in
                await MainActor.run {
                    self.duplicateProgress = "\(completed.formatted()) of \(total.formatted()) candidates"
                }
            }
            guard !Task.isCancelled else { return }
            self.duplicateGroups = result
            self.isFindingDuplicates = false
            self.duplicateProgress = result.isEmpty ? "No byte-identical duplicates found" : "\(result.count.formatted()) duplicate groups"
        }
    }

    func stageSelectedCleanup() {
        guard let metadata = currentScanMetadata else { return }
        let entries = selectedCleanupEntries
        guard !entries.isEmpty else { return }
        let rule = CleanupRule(
            name: "Manual cleanup",
            roots: [FileLocation(path: metadata.rootPath)],
            filter: CleanupFilter(includeHidden: true, includePackages: false),
            action: .moveToTrash,
            limits: CleanupLimits(
                maximumItems: entries.count,
                maximumBytes: entries.reduce(0) { $0 + $1.effectiveSize }
            )
        )
        pendingCleanup = PendingCleanup(rule: rule, candidates: entries)
    }

    func addToCleanup(_ entry: FileEntry) {
        if computedState.cleanupEntriesByID[entry.id] == nil,
           diskCleanupEntriesByID[entry.id] == nil {
            additionalCleanupEntriesByID[entry.id] = entry
        }
        cleanupSelection.insert(entry.id)
    }

    func confirmPendingCleanup() {
        guard let pendingCleanup else { return }
        self.pendingCleanup = nil
        let engine = CleanupEngine()
        Task {
            let run = await Task.detached(priority: .userInitiated) {
                engine.execute(rule: pendingCleanup.rule, candidates: pendingCleanup.candidates)
            }.value
            do {
                try await ruleStore.appendHistory(run)
                cleanupHistory = try await ruleStore.loadHistory()
                cleanupSelection.removeAll()
                notice = run.status == .completed
                    ? "Moved \(run.processedItems.formatted()) items to Trash and reclaimed \(ByteCountFormatter.relief.string(fromByteCount: run.reclaimedBytes))."
                    : run.messages.first ?? "Cleanup completed with warnings."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func chooseRuleRoot() -> FileLocation? {
        let panel = NSOpenPanel()
        panel.title = "Choose a cleanup root"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return FileLocation(path: url.path, bookmark: try? SecurityScopedBookmark.create(for: url))
    }

    func saveRule(_ rule: CleanupRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        persistRules()
    }

    func deleteRule(id: UUID) {
        rules.removeAll { $0.id == id }
        persistRules()
    }

    func toggleRule(_ rule: CleanupRule) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index].isEnabled.toggle()
        rules[index].updatedAt = .now
        persistRules()
    }

    func preview(rule: CleanupRule) {
        previewTask?.cancel()
        isPreviewingAutomation = true
        automationPreview = []
        previewTask = Task { [weak self] in
            guard let self else { return }
            let candidates: [FileEntry]
            if let index = self.selectedDiskIndex,
               let metadata = self.selectedDiskMetadata,
               rule.roots.allSatisfy({
                   metadata.rootPath == $0.path
                       || metadata.rootPath.hasPrefix($0.path == "/" ? "/" : $0.path + "/")
                       || $0.path.hasPrefix(metadata.rootPath == "/" ? "/" : metadata.rootPath + "/")
               }) {
                do {
                    candidates = try await index.cleanupCandidates(for: rule)
                } catch {
                    self.isPreviewingAutomation = false
                    self.errorMessage = error.localizedDescription
                    return
                }
            } else if let snapshot = self.selectedSnapshot,
               rule.roots.allSatisfy({ snapshot.rootPath == $0.path || snapshot.rootPath.hasPrefix($0.path + "/") || $0.path.hasPrefix(snapshot.rootPath + "/") }) {
                candidates = CleanupEngine().candidates(for: rule, in: snapshot)
            } else {
                candidates = await CleanupEngine().scanCandidates(for: rule)
            }
            guard !Task.isCancelled else { return }
            self.automationPreview = candidates
            self.isPreviewingAutomation = false
        }
    }

    func stageRuleRun(_ rule: CleanupRule) {
        preview(rule: rule)
        Task { [weak self] in
            while self?.isPreviewingAutomation == true, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self else { return }
            if rule.action == .moveToTrash {
                self.pendingCleanup = PendingCleanup(rule: rule, candidates: self.automationPreview)
            } else {
                let run = CleanupEngine().execute(rule: rule, candidates: self.automationPreview)
                try? await self.ruleStore.appendHistory(run)
                self.cleanupHistory = (try? await self.ruleStore.loadHistory()) ?? self.cleanupHistory
                self.notice = "Preview matched \(self.automationPreview.count.formatted()) items."
            }
        }
    }

    func setScheduledServiceEnabled(_ enabled: Bool) {
        do {
            if enabled {
                guard scheduledServiceStatus != .enabled,
                      scheduledServiceStatus != .requiresApproval
                else {
                    return
                }
                try Self.agentService.register()
            } else {
                guard scheduledServiceStatus != .notRegistered,
                      scheduledServiceStatus != .notFound
                else {
                    return
                }
                try Self.agentService.unregister()
            }
            scheduledServiceStatus = Self.agentService.status
        } catch {
            scheduledServiceStatus = Self.agentService.status
            errorMessage = error.localizedDescription
        }
    }

    func refreshVolumes() {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeIsInternalKey,
            .volumeIsBrowsableKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []
        volumes = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsBrowsable != false,
                  let total = values.volumeTotalCapacity,
                  let available = values.volumeAvailableCapacityForImportantUsage
            else {
                return nil
            }
            return VolumeSummary(
                url: url,
                name: values.volumeName ?? url.lastPathComponent,
                total: Int64(total),
                available: available,
                isInternal: values.volumeIsInternal == true
            )
        }
        .sorted { lhs, rhs in
            if lhs.isInternal != rhs.isInternal { return lhs.isInternal }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func installDemoScenario() {
        let snapshot = ScanSnapshot.demo()
        selectedSnapshot = snapshot
        selectedDiskMetadata = nil
        selectedDiskIndex = nil
        resetDiskPresentation()
        computedState = SnapshotComputedState.make(for: snapshot)
        focusPath = snapshot.rootPath
        summaries = [snapshot.summary(storageBytes: 742_000)]
        selectedSection = .dashboard
        rules = [
            CleanupRule(
                name: "Old downloads",
                roots: [FileLocation(path: "\(snapshot.rootPath)/Downloads")],
                filter: CleanupFilter(minimumSize: 100_000_000, olderThanDays: 30, categories: [.archive]),
                action: .reviewOnly,
                schedule: .weekly(weekday: 7, hour: 10, minute: 0)
            )
        ]
    }

    private func persistRules() {
        let rules = rules
        Task {
            do {
                try await ruleStore.saveRules(rules)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func apply(snapshot: ScanSnapshot, computed: SnapshotComputedState) {
        searchTask?.cancel()
        navigationTask?.cancel()
        selectedSnapshot = snapshot
        selectedDiskMetadata = nil
        selectedDiskIndex = nil
        resetDiskPresentation()
        computedState = computed
        searchText = ""
        categoryFilter = nil
        activityFilter = nil
        minimumSizeFilter = 0
        searchResults = []
        searchResultsTruncated = false
        selectedEntryID = nil
        cleanupSelection = []
        additionalCleanupEntriesByID = [:]
        duplicateGroups = []
        focusPath = snapshot.rootPath
        scheduleScopeAnalysis()
    }

    private func apply(
        disk index: DiskSnapshotIndex,
        presentation: DiskPresentationState
    ) {
        searchTask?.cancel()
        navigationTask?.cancel()
        scopeAnalysisTask?.cancel()
        selectedSnapshot = nil
        selectedDiskMetadata = presentation.metadata
        selectedDiskIndex = index
        computedState = .empty
        diskVisibleEntries = presentation.rootEntries
        diskCategorySummaries = presentation.overview.categorySummaries
        diskAgeBuckets = presentation.overview.ageBuckets
        diskLargestFiles = presentation.overview.largestFiles
        diskStaleLargeFiles = presentation.overview.staleLargeFiles
        diskCleanupEntries = presentation.overview.cleanupEntries
        diskCleanupEntriesByID = Dictionary(
            uniqueKeysWithValues: diskCleanupEntries.map { ($0.id, $0) }
        )
        searchText = ""
        categoryFilter = nil
        activityFilter = nil
        minimumSizeFilter = 0
        searchResults = []
        searchResultsTruncated = false
        selectedEntryID = nil
        cleanupSelection = []
        additionalCleanupEntriesByID = [:]
        duplicateGroups = []
        focusPath = presentation.metadata.rootPath
        scopeCategorySummaries = diskCategorySummaries
        scopeActivityBuckets = diskAgeBuckets
        isAnalyzingScope = false
    }

    private func resetDiskPresentation() {
        diskVisibleEntries = []
        diskCategorySummaries = []
        diskAgeBuckets = []
        diskLargestFiles = []
        diskStaleLargeFiles = []
        diskCleanupEntries = []
        diskCleanupEntriesByID = [:]
    }

    private func finishScan(id: UUID) {
        guard activeScanID == id else { return }
        scanLifecycle = .idle
        activeScanID = nil
        scanControl = nil
        scanTask = nil
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        guard hasSelectedScan else {
            searchResults = []
            searchResultsTruncated = false
            isSearching = false
            return
        }
        let query = searchText
        let category = categoryFilter
        let activityPeriod = activityFilter
        let minimumSize = minimumSizeFilter
        let scopePath = focus
        let visibleLimit = searchResultLimit
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || category != nil
                || activityPeriod != nil
                || minimumSize > 0
        else {
            searchResults = []
            searchResultsTruncated = false
            isSearching = false
            return
        }
        searchResults = []
        searchResultsTruncated = false
        isSearching = true
        if let index = selectedDiskIndex {
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
                do {
                    let results = try await index.search(
                        query,
                        scopePath: scopePath,
                        minimumSize: minimumSize,
                        category: category,
                        activityPeriod: activityPeriod,
                        limit: visibleLimit + 1
                    )
                    guard let self, !Task.isCancelled, self.focus == scopePath else {
                        return
                    }
                    self.searchResultsTruncated = results.count > visibleLimit
                    self.searchResults = Array(results.prefix(visibleLimit))
                    self.isSearching = false
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.isSearching = false
                    self.errorMessage = error.localizedDescription
                }
            }
            return
        }
        guard let snapshot = selectedSnapshot else {
            searchResults = []
            searchResultsTruncated = false
            isSearching = false
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let results = await Task.detached(priority: .userInitiated) {
                ScanAnalyzer().search(
                    query,
                    in: snapshot,
                    minimumSize: minimumSize,
                    category: category,
                    activityPeriod: activityPeriod,
                    scopePath: scopePath,
                    limit: visibleLimit + 1
                )
            }.value
            guard let self, !Task.isCancelled else { return }
            self.searchResultsTruncated = results.count > visibleLimit
            self.searchResults = Array(results.prefix(visibleLimit))
            self.isSearching = false
        }
    }

    private func scheduleScopeAnalysis() {
        scopeAnalysisTask?.cancel()
        guard let metadata = currentScanMetadata else {
            scopeCategorySummaries = []
            scopeActivityBuckets = []
            isAnalyzingScope = false
            return
        }
        let scopePath = focus
        let category = categoryFilter
        let activityPeriod = activityFilter
        if scopePath == metadata.rootPath, category == nil, activityPeriod == nil {
            scopeCategorySummaries = categorySummaries
            scopeActivityBuckets = ageBuckets
            isAnalyzingScope = false
            return
        }

        isAnalyzingScope = true
        if let index = selectedDiskIndex {
            scopeAnalysisTask = Task { [weak self] in
                do {
                    async let categories = index.categorySummaries(
                        under: scopePath,
                        activityPeriod: activityPeriod
                    )
                    async let activity = index.ageBuckets(
                        under: scopePath,
                        category: category
                    )
                    let state = try await ScopeComputedState(
                        categorySummaries: categories,
                        activityBuckets: activity
                    )
                    guard let self, !Task.isCancelled, self.focus == scopePath else {
                        return
                    }
                    self.scopeCategorySummaries = state.categorySummaries
                    self.scopeActivityBuckets = state.activityBuckets
                    self.isAnalyzingScope = false
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.isAnalyzingScope = false
                    self.errorMessage = error.localizedDescription
                }
            }
            return
        }
        guard let snapshot = selectedSnapshot else {
            isAnalyzingScope = false
            return
        }
        scopeAnalysisTask = Task { [weak self] in
            let state = await Task.detached(priority: .userInitiated) {
                ScopeComputedState.make(
                    for: snapshot,
                    scopePath: scopePath,
                    category: category,
                    activityPeriod: activityPeriod
                )
            }.value
            guard let self, !Task.isCancelled, self.focus == scopePath else { return }
            self.scopeCategorySummaries = state.categorySummaries
            self.scopeActivityBuckets = state.activityBuckets
            self.isAnalyzingScope = false
        }
    }

    private func scheduleVisibleEntries() {
        navigationTask?.cancel()
        guard let index = selectedDiskIndex else { return }
        let scopePath = focus
        navigationTask = Task { [weak self] in
            do {
                let entries = try await index.children(of: scopePath)
                guard let self, !Task.isCancelled, self.focus == scopePath else {
                    return
                }
                self.diskVisibleEntries = entries
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private static let searchResultPageSize = 250
    private static let maximumVisibleSearchResults = 5_000
    private static let agentService = SMAppService.agent(plistName: "com.relief.mac.agent.plist")
}

extension ByteCountFormatter {
    @MainActor
    static let relief: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter
    }()
}
