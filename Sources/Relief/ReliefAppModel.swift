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

private struct CategoryScopeKey: Equatable {
    var scopePath: String
    var activityFilter: FileActivityPeriod?
}

private struct ActivityScopeKey: Equatable {
    var scopePath: String
    var categoryFilter: FileCategory?
}

private struct DiskPresentationState: Sendable {
    var metadata: ScanMetadata
    var overview: ScanOverview
    var rootEntry: FileEntry
    var rootEntries: [FileEntry]

    static func load(from index: DiskSnapshotIndex) async throws -> DiskPresentationState {
        let metadata = try await index.metadata()
        async let overview = index.overview()
        async let rootEntry = index.directory(at: metadata.rootPath)
        async let rootEntries = index.children(of: metadata.rootPath)
        let state = try await (
            overview: overview,
            rootEntry: rootEntry,
            rootEntries: rootEntries
        )
        guard let rootEntry = state.rootEntry else {
            throw ReliefError.invalidSnapshot
        }
        return DiskPresentationState(
            metadata: metadata,
            overview: state.overview,
            rootEntry: rootEntry,
            rootEntries: state.rootEntries
        )
    }
}

private struct DiskScopeState: Sendable {
    var entry: FileEntry
    var children: [FileEntry]

    static func load(
        from index: DiskSnapshotIndex,
        path: String
    ) async throws -> DiskScopeState {
        async let entry = index.directory(at: path)
        async let children = index.children(of: path)
        let state = try await (entry: entry, children: children)
        guard let entry = state.entry else {
            throw ReliefError.invalidSnapshot
        }
        return DiskScopeState(entry: entry, children: state.children)
    }
}

@MainActor
@Observable
final class ReliefAppModel {
    var selectedSection: AppSection = .dashboard
    var exploreViewMode: ExploreViewMode = .treemap {
        didSet {
            guard oldValue != exploreViewMode else { return }
            scheduleScopeAnalysisIfNeeded()
        }
    }
    var selectedSettingsCategory: ReliefSettingsCategory = .general
    var summaries: [ScanSummary] = []
    var currentScanMetadata: ScanMetadata?
    var scanProgress: ScanProgress?
    var scanLifecycle: ScanLifecycleState = .idle
    var fullDiskAccessStatus = FullDiskAccessProbe().check()
    var isLoadingSnapshot = false
    var isLoadingDirectory = false
    var focusPath: String? {
        didSet {
            guard oldValue != focusPath else { return }
            selectedEntryID = nil
            searchResultLimit = Self.searchResultPageSize
            if loadedDirectoryPath != focus {
                scheduleVisibleEntries()
            }
            if !suppressFilterScheduling {
                scheduleSearch()
            }
            scheduleScopeAnalysisIfNeeded()
        }
    }
    var searchText = "" {
        didSet {
            searchResultLimit = Self.searchResultPageSize
            if !suppressFilterScheduling {
                scheduleSearch()
            }
        }
    }
    var categoryFilter: FileCategory? {
        didSet {
            selectedEntryID = nil
            searchResultLimit = Self.searchResultPageSize
            if !suppressFilterScheduling {
                scheduleSearch()
                scheduleScopeAnalysisIfNeeded()
            }
        }
    }
    var activityFilter: FileActivityPeriod? {
        didSet {
            selectedEntryID = nil
            searchResultLimit = Self.searchResultPageSize
            if !suppressFilterScheduling {
                scheduleSearch()
                scheduleScopeAnalysisIfNeeded()
            }
        }
    }
    var minimumSizeFilter: Int64 = 0 {
        didSet {
            searchResultLimit = Self.searchResultPageSize
            if !suppressFilterScheduling {
                scheduleSearch()
            }
        }
    }
    var searchResults: [FileEntry] = []
    var searchResultsTruncated = false
    var searchResultLimit = 250
    var isSearching = false
    var scopeCategorySummaries: [CategorySummary] = []
    var scopeActivityBuckets: [AgeBucket] = []
    var isAnalyzingScope = false
    var visibleDirectoryEntries: [FileEntry] = []
    var focusEntry: FileEntry?
    var categorySummaries: [CategorySummary] = []
    var ageBuckets: [AgeBucket] = []
    var largestFiles: [FileEntry] = []
    var staleLargeFiles: [FileEntry] = []
    var cleanupEntries: [FileEntry] = []
    var selectedEntryID: UUID?
    var isInspectorPresented = false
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
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var scopeAnalysisTask: Task<Void, Never>?
    @ObservationIgnored private var navigationTask: Task<Void, Never>?
    @ObservationIgnored private var selectedDiskIndex: DiskSnapshotIndex?
    @ObservationIgnored private var loadedDirectoryPath: String?
    @ObservationIgnored private var loadedCategoryScope: CategoryScopeKey?
    @ObservationIgnored private var loadedActivityScope: ActivityScopeKey?
    @ObservationIgnored private var suppressFilterScheduling = false
    @ObservationIgnored private var cleanupEntriesByID: [UUID: FileEntry] = [:]
    @ObservationIgnored private var additionalCleanupEntriesByID: [UUID: FileEntry] = [:]

    init() {
        refreshVolumes()
        refreshSystemAccess()
        scheduledServiceStatus = Self.agentService.status
        Task { await reloadPersistence() }
    }

    deinit {
        let control = scanControl
        Task { await control?.cancel() }
        scanTask?.cancel()
        duplicateTask?.cancel()
        loadTask?.cancel()
        previewTask?.cancel()
        cleanupTask?.cancel()
        searchTask?.cancel()
        scopeAnalysisTask?.cancel()
        navigationTask?.cancel()
    }

    var focus: String {
        focusPath ?? currentScanMetadata?.rootPath ?? ""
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

    var hasActiveFilters: Bool {
        searchText.nilIfBlank != nil
            || categoryFilter != nil
            || activityFilter != nil
            || minimumSizeFilter > 0
    }

    var visibleEntries: [FileEntry] {
        guard hasSelectedScan else { return [] }
        return hasActiveFilters ? searchResults : visibleDirectoryEntries
    }

    var selectedEntry: FileEntry? {
        guard let selectedEntryID else { return nil }
        return visibleEntries.first { $0.id == selectedEntryID }
            ?? searchResults.first { $0.id == selectedEntryID }
            ?? cleanupEntriesByID[selectedEntryID]
            ?? additionalCleanupEntriesByID[selectedEntryID]
    }

    var informationEntry: FileEntry? {
        selectedEntry ?? focusEntry
    }

    var selectedCleanupEntries: [FileEntry] {
        cleanupSelection.compactMap { id in
            cleanupEntriesByID[id] ?? additionalCleanupEntriesByID[id]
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
        guard let url = chooseDirectory(
            title: "Choose a folder or volume to scan",
            prompt: "Scan"
        ) else {
            return
        }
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
            $0.rootPath == standardizedRootPath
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
                let index = try await self.snapshotStore.index(id: snapshot.id)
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
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let index = try await self.snapshotStore.index(id: id)
                let presentation = try await DiskPresentationState.load(from: index)
                guard !Task.isCancelled else { return }
                self.apply(disk: index, presentation: presentation)
                self.isLoadingSnapshot = false
                self.selectedSection = section
            } catch is CancellationError {
                return
            } catch {
                self.isLoadingSnapshot = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func deleteSnapshot(id: UUID) {
        Task {
            do {
                try await snapshotStore.delete(id: id)
                if currentScanMetadata?.id == id {
                    currentScanMetadata = nil
                    selectedDiskIndex = nil
                    focusPath = nil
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
        if entry.isDirectory {
            let targetPath = FilePath.standardized(entry.path)
            navigate(toPath: targetPath)
            if focus == targetPath {
                focusEntry = entry
            }
        } else {
            selectedEntryID = entry.id
        }
    }

    func navigate(toPath path: String) {
        guard let metadata = currentScanMetadata else { return }
        let standardized = FilePath.standardized(path)
        guard FilePath.isStandardizedDescendant(standardized, of: metadata.rootPath) else {
            return
        }
        suppressFilterScheduling = true
        searchText = ""
        categoryFilter = nil
        activityFilter = nil
        minimumSizeFilter = 0
        searchResultLimit = Self.searchResultPageSize
        suppressFilterScheduling = false

        searchTask?.cancel()
        searchResults = []
        searchResultsTruncated = false
        isSearching = false
        selectedEntryID = nil

        if focusPath != standardized {
            focusEntry = nil
            focusPath = standardized
        } else {
            if loadedDirectoryPath != standardized {
                scheduleVisibleEntries()
            }
            scheduleScopeAnalysisIfNeeded()
        }
    }

    func showInformation(for entry: FileEntry) {
        selectedEntryID = entry.id
        isInspectorPresented = true
    }

    func navigateUp() {
        guard let metadata = currentScanMetadata, focus != metadata.rootPath else { return }
        let parent = URL(fileURLWithPath: focus).deletingLastPathComponent().path
        navigate(
            toPath: FilePath.isStandardizedDescendant(parent, of: metadata.rootPath)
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
        reveal(path: entry.path)
    }

    func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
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
            guard let index = self.selectedDiskIndex else {
                self.isFindingDuplicates = false
                return
            }
            do {
                let entries = try await index.duplicateCandidates()
                guard !Task.isCancelled else { return }
                let result = await DuplicateFinder().findDuplicates(in: entries) { completed, total in
                    await MainActor.run {
                        self.duplicateProgress = "\(completed.formatted()) of \(total.formatted()) candidates"
                    }
                }
                guard !Task.isCancelled else { return }
                self.duplicateGroups = result
                self.isFindingDuplicates = false
                self.duplicateProgress = result.isEmpty
                    ? "No byte-identical duplicates found"
                    : "\(result.count.formatted()) duplicate groups"
            } catch is CancellationError {
                return
            } catch {
                self.isFindingDuplicates = false
                self.errorMessage = error.localizedDescription
            }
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
        if cleanupEntriesByID[entry.id] == nil {
            additionalCleanupEntriesByID[entry.id] = entry
        }
        cleanupSelection.insert(entry.id)
    }

    func confirmPendingCleanup() {
        guard let pendingCleanup else { return }
        self.pendingCleanup = nil
        cleanupTask?.cancel()
        let engine = CleanupEngine()
        cleanupTask = Task { [weak self] in
            let run = await engine.executeAsync(
                rule: pendingCleanup.rule,
                candidates: pendingCleanup.candidates
            )
            guard let self, !Task.isCancelled else { return }
            do {
                try await self.ruleStore.appendHistory(run)
                self.cleanupHistory = try await self.ruleStore.loadHistory()
                self.cleanupSelection.removeAll()
                self.notice = run.status == .completed
                    ? "Moved \(run.processedItems.formatted()) items to Trash and reclaimed \(ByteCountFormatter.relief.string(fromByteCount: run.reclaimedBytes))."
                    : run.messages.first ?? "Cleanup completed with warnings."
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func chooseRuleRoot() -> FileLocation? {
        guard let url = chooseDirectory(
            title: "Choose a cleanup root",
            prompt: "Choose"
        ) else {
            return nil
        }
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
        previewTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.evaluatePreview(for: rule)
        }
    }

    func stageRuleRun(_ rule: CleanupRule) {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let self, let candidates = await self.evaluatePreview(for: rule) else { return }
            if rule.action == .moveToTrash {
                self.pendingCleanup = PendingCleanup(rule: rule, candidates: candidates)
            } else {
                let run = await CleanupEngine().executeAsync(rule: rule, candidates: candidates)
                guard !Task.isCancelled else { return }
                do {
                    try await self.ruleStore.appendHistory(run)
                    self.cleanupHistory = try await self.ruleStore.loadHistory()
                    self.notice = "Preview matched \(candidates.count.formatted()) items."
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func evaluatePreview(for rule: CleanupRule) async -> [FileEntry]? {
        isPreviewingAutomation = true
        automationPreview = []
        let candidates: [FileEntry]
        if let index = selectedDiskIndex,
           let metadata = currentScanMetadata,
           rule.roots.allSatisfy({
               let rootPath = FilePath.standardized($0.path)
               return FilePath.isStandardizedDescendant(metadata.rootPath, of: rootPath)
                   || FilePath.isStandardizedDescendant(rootPath, of: metadata.rootPath)
           }) {
            do {
                candidates = try await index.cleanupCandidates(for: rule)
            } catch is CancellationError {
                isPreviewingAutomation = false
                return nil
            } catch {
                isPreviewingAutomation = false
                errorMessage = error.localizedDescription
                return nil
            }
        } else {
            candidates = await CleanupEngine().scanCandidates(for: rule)
        }
        guard !Task.isCancelled else {
            isPreviewingAutomation = false
            return nil
        }
        automationPreview = candidates
        isPreviewingAutomation = false
        return candidates
    }

    private func chooseDirectory(title: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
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

    private func apply(
        disk index: DiskSnapshotIndex,
        presentation: DiskPresentationState
    ) {
        searchTask?.cancel()
        navigationTask?.cancel()
        scopeAnalysisTask?.cancel()
        suppressFilterScheduling = true
        currentScanMetadata = presentation.metadata
        selectedDiskIndex = index
        focusEntry = presentation.rootEntry
        visibleDirectoryEntries = presentation.rootEntries
        loadedDirectoryPath = presentation.metadata.rootPath
        isLoadingDirectory = false
        categorySummaries = presentation.overview.categorySummaries
        ageBuckets = presentation.overview.ageBuckets
        largestFiles = presentation.overview.largestFiles
        staleLargeFiles = presentation.overview.staleLargeFiles
        cleanupEntries = presentation.overview.cleanupEntries
        cleanupEntriesByID = Dictionary(
            uniqueKeysWithValues: cleanupEntries.map { ($0.id, $0) }
        )
        searchText = ""
        categoryFilter = nil
        activityFilter = nil
        minimumSizeFilter = 0
        searchResults = []
        searchResultsTruncated = false
        isSearching = false
        selectedEntryID = nil
        isInspectorPresented = false
        cleanupSelection = []
        additionalCleanupEntriesByID = [:]
        duplicateGroups = []
        scopeCategorySummaries = categorySummaries
        scopeActivityBuckets = ageBuckets
        loadedCategoryScope = CategoryScopeKey(
            scopePath: presentation.metadata.rootPath,
            activityFilter: nil
        )
        loadedActivityScope = ActivityScopeKey(
            scopePath: presentation.metadata.rootPath,
            categoryFilter: nil
        )
        isAnalyzingScope = false
        focusPath = presentation.metadata.rootPath
        suppressFilterScheduling = false
    }

    private func resetDiskPresentation() {
        focusEntry = nil
        visibleDirectoryEntries = []
        loadedDirectoryPath = nil
        isLoadingDirectory = false
        loadedCategoryScope = nil
        loadedActivityScope = nil
        scopeCategorySummaries = []
        scopeActivityBuckets = []
        isAnalyzingScope = false
        categorySummaries = []
        ageBuckets = []
        largestFiles = []
        staleLargeFiles = []
        cleanupEntries = []
        cleanupEntriesByID = [:]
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
        guard hasSelectedScan, hasActiveFilters else {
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
        searchResults = []
        searchResultsTruncated = false
        isSearching = true
        guard let index = selectedDiskIndex else {
            isSearching = false
            return
        }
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
    }

    private func scheduleScopeAnalysisIfNeeded() {
        scopeAnalysisTask?.cancel()
        guard let metadata = currentScanMetadata else {
            scopeCategorySummaries = []
            scopeActivityBuckets = []
            loadedCategoryScope = nil
            loadedActivityScope = nil
            isAnalyzingScope = false
            return
        }
        let scopePath = focus
        switch exploreViewMode {
        case .treemap, .list:
            isAnalyzingScope = false
            return

        case .types:
            guard categoryFilter == nil else {
                isAnalyzingScope = false
                return
            }
            let activityPeriod = activityFilter
            let key = CategoryScopeKey(scopePath: scopePath, activityFilter: activityPeriod)
            if scopePath == metadata.rootPath, activityPeriod == nil {
                scopeCategorySummaries = categorySummaries
                loadedCategoryScope = key
                isAnalyzingScope = false
                return
            }
            if loadedCategoryScope == key {
                isAnalyzingScope = false
                return
            }
            scopeCategorySummaries = []
            loadedCategoryScope = nil
            isAnalyzingScope = true
            guard let index = selectedDiskIndex else {
                isAnalyzingScope = false
                return
            }
            scopeAnalysisTask = Task { [weak self] in
                do {
                    let categories = try await index.categorySummaries(
                        under: scopePath,
                        activityPeriod: activityPeriod
                    )
                    guard let self,
                          !Task.isCancelled,
                          self.focus == scopePath,
                          self.activityFilter == activityPeriod
                    else {
                        return
                    }
                    self.scopeCategorySummaries = categories
                    self.loadedCategoryScope = key
                    self.isAnalyzingScope = false
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.isAnalyzingScope = false
                    self.errorMessage = error.localizedDescription
                }
            }

        case .activity:
            guard activityFilter == nil else {
                isAnalyzingScope = false
                return
            }
            let category = categoryFilter
            let key = ActivityScopeKey(scopePath: scopePath, categoryFilter: category)
            if scopePath == metadata.rootPath, category == nil {
                scopeActivityBuckets = ageBuckets
                loadedActivityScope = key
                isAnalyzingScope = false
                return
            }
            if loadedActivityScope == key {
                isAnalyzingScope = false
                return
            }
            scopeActivityBuckets = []
            loadedActivityScope = nil
            isAnalyzingScope = true
            guard let index = selectedDiskIndex else {
                isAnalyzingScope = false
                return
            }
            scopeAnalysisTask = Task { [weak self] in
                do {
                    let buckets = try await index.ageBuckets(
                        under: scopePath,
                        category: category
                    )
                    guard let self,
                          !Task.isCancelled,
                          self.focus == scopePath,
                          self.categoryFilter == category
                    else {
                        return
                    }
                    self.scopeActivityBuckets = buckets
                    self.loadedActivityScope = key
                    self.isAnalyzingScope = false
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.isAnalyzingScope = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func scheduleVisibleEntries() {
        navigationTask?.cancel()
        guard let index = selectedDiskIndex else {
            visibleDirectoryEntries = []
            loadedDirectoryPath = nil
            isLoadingDirectory = false
            return
        }
        let scopePath = focus
        visibleDirectoryEntries = []
        loadedDirectoryPath = nil
        isLoadingDirectory = true
        navigationTask = Task { [weak self] in
            do {
                let state = try await DiskScopeState.load(
                    from: index,
                    path: scopePath
                )
                guard let self, !Task.isCancelled, self.focus == scopePath else {
                    return
                }
                self.focusEntry = state.entry
                self.visibleDirectoryEntries = state.children
                self.loadedDirectoryPath = scopePath
                self.isLoadingDirectory = false
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isLoadingDirectory = false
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
