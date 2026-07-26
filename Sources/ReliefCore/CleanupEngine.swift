import Foundation
import IOKit.ps
import os

public struct RuleMatcher: Sendable {
    public init() {}

    public func matches(_ entry: FileEntry, filter: CleanupFilter, now: Date = .now) -> Bool {
        guard !entry.isDirectory else { return false }
        if !filter.includeHidden, entry.isHidden { return false }
        if !filter.includePackages, entry.isPackage { return false }
        if let minimumSize = filter.minimumSize, entry.effectiveSize < minimumSize { return false }
        if let maximumSize = filter.maximumSize, entry.effectiveSize > maximumSize { return false }
        if let days = filter.olderThanDays {
            guard let modifiedAt = entry.modifiedAt,
                  modifiedAt <= now.addingTimeInterval(-TimeInterval(days) * 86_400)
            else {
                return false
            }
        }
        if !filter.extensions.isEmpty {
            let extensionName = URL(fileURLWithPath: entry.path).pathExtension.lowercased()
            if !filter.extensions.map({ $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }).contains(extensionName) {
                return false
            }
        }
        if !filter.categories.isEmpty, !filter.categories.contains(entry.category) {
            return false
        }
        if let nameContains = filter.nameContains?.nilIfBlank,
           !entry.name.localizedCaseInsensitiveContains(nameContains) {
            return false
        }
        if let pathContains = filter.pathContains?.nilIfBlank,
           !entry.path.localizedCaseInsensitiveContains(pathContains) {
            return false
        }
        if let expression = filter.regularExpression?.nilIfBlank {
            guard let regex = try? NSRegularExpression(pattern: expression, options: [.caseInsensitive]) else {
                return false
            }
            let range = NSRange(entry.name.startIndex..., in: entry.name)
            if regex.firstMatch(in: entry.name, range: range) == nil {
                return false
            }
        }
        let standardizedPath = URL(fileURLWithPath: entry.path).standardizedFileURL.path
        if filter.excludedPathPrefixes.contains(where: {
            let prefix = URL(fileURLWithPath: $0).standardizedFileURL.path
            return standardizedPath == prefix || standardizedPath.hasPrefix(prefix + "/")
        }) {
            return false
        }
        return true
    }
}

public struct RuleScheduleEvaluator: Sendable {
    public init() {}

    public func nextRun(after date: Date, schedule: RuleSchedule, calendar: Calendar = .current) -> Date? {
        switch schedule {
        case .manual:
            return nil
        case let .hourly(minute):
            return calendar.nextDate(
                after: date,
                matching: DateComponents(minute: clamped(minute, 0...59), second: 0),
                matchingPolicy: .nextTime
            )
        case let .daily(hour, minute):
            return calendar.nextDate(
                after: date,
                matching: DateComponents(hour: clamped(hour, 0...23), minute: clamped(minute, 0...59), second: 0),
                matchingPolicy: .nextTime
            )
        case let .weekly(weekday, hour, minute):
            var components = DateComponents()
            components.weekday = clamped(weekday, 1...7)
            components.hour = clamped(hour, 0...23)
            components.minute = clamped(minute, 0...59)
            components.second = 0
            return calendar.nextDate(
                after: date,
                matching: components,
                matchingPolicy: .nextTime
            )
        case let .monthly(day, hour, minute):
            var components = DateComponents()
            components.day = clamped(day, 1...28)
            components.hour = clamped(hour, 0...23)
            components.minute = clamped(minute, 0...59)
            components.second = 0
            return calendar.nextDate(
                after: date,
                matching: components,
                matchingPolicy: .nextTime
            )
        case let .interval(minutes):
            return date.addingTimeInterval(TimeInterval(max(minutes, 1) * 60))
        }
    }

    public func isDue(_ rule: CleanupRule, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard rule.isEnabled, rule.schedule != .manual else { return false }
        let basis = rule.lastRunAt ?? rule.createdAt
        guard let next = nextRun(after: basis, schedule: rule.schedule, calendar: calendar) else { return false }
        return next <= now
    }

    private func clamped(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

public struct CleanupEngine: Sendable {
    private static let signposter = OSSignposter(
        subsystem: "com.relief.mac",
        category: "Cleanup"
    )
    private static let protectedPrefixes = [
        "/System",
        "/Library",
        "/bin",
        "/sbin",
        "/usr",
        "/private",
        "/Applications"
    ]

    public init() {}

    public func candidates(
        for rule: CleanupRule,
        in snapshot: ScanSnapshot,
        now: Date = .now
    ) -> [FileEntry] {
        let matcher = RuleMatcher()
        var bytes: Int64 = 0
        var result: [FileEntry] = []
        for entry in snapshot.entries
            .filter({ item in rule.roots.contains(where: { item.isDescendant(of: $0.path) }) })
            .filter({ matcher.matches($0, filter: rule.filter, now: now) })
            .sorted(by: { $0.effectiveSize > $1.effectiveSize }) {
            guard result.count < rule.limits.maximumItems else { break }
            guard bytes + entry.effectiveSize <= rule.limits.maximumBytes else { continue }
            result.append(entry)
            bytes += entry.effectiveSize
        }
        return result
    }

    public func scanCandidates(for rule: CleanupRule, now: Date = .now) async -> [FileEntry] {
        var result: [FileEntry] = []
        for location in rule.roots {
            if Task.isCancelled { return [] }
            do {
                let access = try SecurityScopedAccess(location: location)
                defer { access.stop() }
                let snapshot = try await FileScanner().scan(
                    root: access.url,
                    options: ScanOptions(
                        includeHidden: rule.filter.includeHidden,
                        scanPackageContents: false,
                        stayOnVolume: true,
                        excludedPathPrefixes: rule.filter.excludedPathPrefixes
                    )
                )
                result.append(contentsOf: candidates(for: rule, in: snapshot, now: now))
            } catch {
                continue
            }
        }
        return Array(result.sorted { $0.effectiveSize > $1.effectiveSize }.prefix(rule.limits.maximumItems))
    }

    public func execute(
        rule: CleanupRule,
        candidates: [FileEntry],
        now: Date = .now
    ) -> CleanupRun {
        let signpostID = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("ExecuteRule", id: signpostID)
        defer { Self.signposter.endInterval("ExecuteRule", interval) }
        let startedAt = now
        if rule.action == .reviewOnly {
            return CleanupRun(
                ruleID: rule.id,
                ruleName: rule.name,
                startedAt: startedAt,
                finishedAt: .now,
                status: .previewed,
                matchedItems: candidates.count,
                processedItems: 0,
                reclaimedBytes: candidates.reduce(0) { $0 + $1.effectiveSize },
                messages: ["Review-only rule. No files were changed."]
            )
        }

        var processed = 0
        var reclaimed: Int64 = 0
        var messages: [String] = []
        for entry in candidates {
            if processed >= rule.limits.maximumItems || reclaimed + entry.effectiveSize > rule.limits.maximumBytes {
                break
            }
            do {
                try validate(entry: entry, roots: rule.roots)
                try validateUnchanged(entry)
                var resultingURL: NSURL?
                try FileManager.default.trashItem(
                    at: URL(fileURLWithPath: entry.path),
                    resultingItemURL: &resultingURL
                )
                processed += 1
                reclaimed += entry.effectiveSize
            } catch {
                messages.append(error.localizedDescription)
            }
        }
        let status: CleanupRunStatus = messages.isEmpty ? .completed : (processed > 0 ? .partial : .failed)
        return CleanupRun(
            ruleID: rule.id,
            ruleName: rule.name,
            startedAt: startedAt,
            finishedAt: .now,
            status: status,
            matchedItems: candidates.count,
            processedItems: processed,
            reclaimedBytes: reclaimed,
            messages: messages
        )
    }

    public func validate(entry: FileEntry, roots: [FileLocation]) throws {
        let path = URL(fileURLWithPath: entry.path).standardizedFileURL.path
        guard path != "/",
              roots.contains(where: { entry.isDescendant(of: $0.path) }),
              !Self.protectedPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") })
        else {
            throw ReliefError.unsafeCleanupPath(entry.path)
        }
    }

    private func validateUnchanged(_ entry: FileEntry) throws {
        let url = URL(fileURLWithPath: entry.path)
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isDirectory != true else {
            throw ReliefError.unsafeCleanupPath(entry.path)
        }
        if let fileSize = values.fileSize, Int64(fileSize) != entry.logicalSize {
            throw ReliefError.changedSinceScan(entry.path)
        }
        if let expected = entry.modifiedAt,
           let actual = values.contentModificationDate,
           abs(actual.timeIntervalSince(expected)) > 1 {
            throw ReliefError.changedSinceScan(entry.path)
        }
    }
}

public final class SecurityScopedAccess {
    public let url: URL
    private let didStart: Bool

    public init(location: FileLocation) throws {
        if let bookmark = location.bookmark {
            var stale = false
            url = try URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            didStart = url.startAccessingSecurityScopedResource()
        } else {
            url = URL(fileURLWithPath: location.path)
            didStart = false
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ReliefError.missingBookmark(location.path)
        }
    }

    public func stop() {
        if didStart {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        stop()
    }
}

public enum SecurityScopedBookmark {
    public static func create(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    public static func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url, isStale)
    }
}

public struct SystemPowerState: Equatable, Sendable {
    public var isOnBattery: Bool
    public var isLowPowerModeEnabled: Bool

    public init(isOnBattery: Bool, isLowPowerModeEnabled: Bool) {
        self.isOnBattery = isOnBattery
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
    }

    public static var current: SystemPowerState {
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let sourceList = info.flatMap { IOPSCopyPowerSourcesList($0)?.takeRetainedValue() as? [CFTypeRef] } ?? []
        let onBattery = sourceList.contains { source in
            guard
                let info,
                let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                let state = description[kIOPSPowerSourceStateKey] as? String
            else {
                return false
            }
            return state == kIOPSBatteryPowerValue
        }
        return SystemPowerState(
            isOnBattery: onBattery,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }
}

private extension String {
    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
