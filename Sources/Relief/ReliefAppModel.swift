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
    case age = "Age"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .treemap: "square.grid.3x3.fill"
        case .list: "list.bullet"
        case .types: "chart.bar.xaxis"
        case .age: "clock"
        }
    }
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

@MainActor
@Observable
final class ReliefAppModel {
    var selectedSection: AppSection = .dashboard
    var exploreViewMode: ExploreViewMode = .treemap
    var summaries: [ScanSummary] = []
    var selectedSnapshot: ScanSnapshot?
    var scanProgress: ScanProgress?
    var isScanning = false
    var isLoadingSnapshot = false
    var focusPath: String?
    var searchText = ""
    var categoryFilter: FileCategory?
    var minimumSizeFilter: Int64 = 0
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
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var duplicateTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    init() {
        refreshVolumes()
        scheduledServiceStatus = Self.agentService.status
        Task { await reloadPersistence() }
#if DEBUG
        if CommandLine.arguments.contains("-ReliefDemoQA") {
            installDemoScenario()
        }
#endif
    }

    deinit {
        scanTask?.cancel()
        duplicateTask?.cancel()
        loadTask?.cancel()
        previewTask?.cancel()
    }

    var focus: String {
        focusPath ?? selectedSnapshot?.rootPath ?? ""
    }

    var visibleEntries: [FileEntry] {
        guard let snapshot = selectedSnapshot else { return [] }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || categoryFilter != nil
            || minimumSizeFilter > 0 {
            return ScanAnalyzer().search(
                searchText,
                in: snapshot,
                minimumSize: minimumSizeFilter,
                category: categoryFilter
            )
        }
        return ScanAnalyzer().children(of: focus, in: snapshot)
    }

    var selectedEntry: FileEntry? {
        guard let selectedEntryID, let snapshot = selectedSnapshot else { return nil }
        return snapshot.entries.first { $0.id == selectedEntryID }
    }

    var categorySummaries: [CategorySummary] {
        selectedSnapshot.map { ScanAnalyzer().categorySummaries(in: $0) } ?? []
    }

    var ageBuckets: [AgeBucket] {
        selectedSnapshot.map { ScanAnalyzer().ageBuckets(in: $0) } ?? []
    }

    var largestFiles: [FileEntry] {
        selectedSnapshot.map { ScanAnalyzer().largestFiles(in: $0, limit: 50) } ?? []
    }

    var staleLargeFiles: [FileEntry] {
        selectedSnapshot.map {
            ScanAnalyzer().staleFiles(in: $0, olderThanDays: 180, minimumSize: 100_000_000, limit: 100)
        } ?? []
    }

    var selectedCleanupEntries: [FileEntry] {
        guard let snapshot = selectedSnapshot else { return [] }
        return snapshot.entries.filter { cleanupSelection.contains($0.id) }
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
        startScan(url: url)
    }

    func startScan(url: URL) {
        scanTask?.cancel()
        selectedSection = .scan
        isScanning = true
        scanProgress = ScanProgress(
            currentPath: url.path,
            itemCount: 0,
            totalLogicalSize: 0,
            totalAllocatedSize: 0,
            elapsed: 0
        )
        errorMessage = nil
        let scanner = FileScanner()
        scanTask = Task { [weak self] in
            guard let self else { return }
            let didStart = url.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    url.stopAccessingSecurityScopedResource()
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
                    root: url,
                    options: ScanOptions(
                        includeHidden: includesHidden,
                        scanPackageContents: scansPackages
                    )
                ) { progress in
                    await MainActor.run {
                        self.scanProgress = progress
                    }
                }
                guard !Task.isCancelled else { return }
                _ = try await self.snapshotStore.save(snapshot)
                self.selectedSnapshot = snapshot
                self.focusPath = snapshot.rootPath
                self.searchText = ""
                self.categoryFilter = nil
                self.cleanupSelection = []
                self.summaries = try await self.snapshotStore.summaries()
                self.isScanning = false
                self.selectedSection = .explore
                self.notice = "Scanned \(snapshot.fileCount.formatted()) items in \(snapshot.duration.formatted(.number.precision(.fractionLength(1)))) seconds."
            } catch is CancellationError {
                self.isScanning = false
                self.notice = "Scan cancelled."
            } catch {
                self.isScanning = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    func openSnapshot(id: UUID, section: AppSection = .explore) {
        loadTask?.cancel()
        isLoadingSnapshot = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.snapshotStore.load(id: id)
                guard !Task.isCancelled else { return }
                self.selectedSnapshot = snapshot
                self.focusPath = snapshot.rootPath
                self.selectedEntryID = nil
                self.cleanupSelection = []
                self.duplicateGroups = []
                self.isLoadingSnapshot = false
                self.selectedSection = section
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
                if selectedSnapshot?.id == id {
                    selectedSnapshot = nil
                    focusPath = nil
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
            focusPath = entry.path
            searchText = ""
            categoryFilter = nil
            selectedEntryID = nil
        }
    }

    func navigateUp() {
        guard let snapshot = selectedSnapshot, focus != snapshot.rootPath else { return }
        let parent = URL(fileURLWithPath: focus).deletingLastPathComponent().path
        focusPath = parent.hasPrefix(snapshot.rootPath) ? parent : snapshot.rootPath
        selectedEntryID = nil
    }

    func reveal(_ entry: FileEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
    }

    func open(_ entry: FileEntry) {
        NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
    }

    func findDuplicates() {
        guard let snapshot = selectedSnapshot else { return }
        duplicateTask?.cancel()
        isFindingDuplicates = true
        duplicateProgress = "Preparing candidates"
        duplicateTask = Task { [weak self] in
            guard let self else { return }
            let result = await DuplicateFinder().findDuplicates(in: snapshot.entries) { completed, total in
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
        guard let snapshot = selectedSnapshot else { return }
        let entries = selectedCleanupEntries
        guard !entries.isEmpty else { return }
        let rule = CleanupRule(
            name: "Manual cleanup",
            roots: [FileLocation(path: snapshot.rootPath)],
            filter: CleanupFilter(includeHidden: true, includePackages: false),
            action: .moveToTrash,
            limits: CleanupLimits(
                maximumItems: entries.count,
                maximumBytes: entries.reduce(0) { $0 + $1.effectiveSize }
            )
        )
        pendingCleanup = PendingCleanup(rule: rule, candidates: entries)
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
            if let snapshot = self.selectedSnapshot,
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
                try Self.agentService.register()
            } else {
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
