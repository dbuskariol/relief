import ReliefCore
import SwiftUI

struct AutomationsView: View {
    @Environment(ReliefAppModel.self) private var model
    @State private var presentsEditor = false
    @State private var editingRule: CleanupRule?

    var body: some View {
        PageScaffold(
            title: "Automations",
            subtitle: "Precise, bounded cleanup rules with native scheduling and recoverable actions",
            actions: {
                Button {
                    editingRule = nil
                    presentsEditor = true
                } label: {
                    Label("New Rule", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        ) {
            ReliefCard {
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.mint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Safety is part of every rule")
                            .font(.headline)
                        Text("Scheduled cleanup can only operate inside folders you explicitly select. Limits cap each run, protected system paths are rejected, changed files are skipped, and the only destructive action is moving files to Trash.")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if model.rules.isEmpty {
                EmptyWorkspace(
                    symbol: "clock.badge.checkmark",
                    title: "No cleanup rules",
                    message: "Create granular rules for old downloads, stale installers, build artifacts, archives, or any other local workflow.",
                    actionTitle: "Create Rule",
                    action: {
                        editingRule = nil
                        presentsEditor = true
                    }
                )
            } else {
                ForEach(model.rules) { rule in
                    AutomationRuleCard(
                        rule: rule,
                        edit: {
                            editingRule = rule
                            presentsEditor = true
                        }
                    )
                }
            }

            if model.isPreviewingAutomation {
                ReliefCard {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Evaluating rule without changing files…")
                    }
                }
            } else if !model.automationPreview.isEmpty {
                SectionHeader(
                    title: "Latest Preview",
                    subtitle: "\(model.automationPreview.count.formatted()) matched items · \(ByteCountFormatter.relief.string(fromByteCount: model.automationPreview.reduce(0) { $0 + $1.effectiveSize }))"
                )
                ReliefCard {
                    VStack(spacing: 0) {
                        ForEach(model.automationPreview.prefix(20)) { entry in
                            HStack {
                                EntryIcon(entry: entry)
                                Text(entry.path)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize))
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 6)
                            if entry.id != model.automationPreview.prefix(20).last?.id { Divider() }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $presentsEditor) {
            RuleEditorSheet(existingRule: editingRule)
                .environment(model)
        }
    }
}

private struct AutomationRuleCard: View {
    @Environment(ReliefAppModel.self) private var model
    var rule: CleanupRule
    var edit: () -> Void

    var body: some View {
        ReliefCard {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top, spacing: 12) {
                    Button {
                        model.toggleRule(rule)
                    } label: {
                        Image(systemName: rule.isEnabled ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(rule.isEnabled ? .green : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(rule.isEnabled ? "Disable \(rule.name)" : "Enable \(rule.name)")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.name)
                            .font(.headline)
                        Text(rule.roots.map(\.path).joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    StateBadge(
                        text: rule.action == .reviewOnly ? "Review only" : "Trash",
                        color: rule.action == .reviewOnly ? .blue : .orange
                    )
                    StateBadge(text: rule.schedule.displayName, color: .purple)
                }

                HStack(spacing: 18) {
                    Label(filterSummary, systemImage: "line.3.horizontal.decrease.circle")
                    Label("Max \(rule.limits.maximumItems.formatted()) items", systemImage: "number")
                    Label(ByteCountFormatter.relief.string(fromByteCount: rule.limits.maximumBytes), systemImage: "gauge.with.dots.needle.50percent")
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Divider()
                HStack {
                    Button("Preview") { model.preview(rule: rule) }
                    Button(rule.action == .reviewOnly ? "Run Preview" : "Run Now") {
                        model.stageRuleRun(rule)
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Edit", action: edit)
                    Menu {
                        Button("Delete Rule", role: .destructive) {
                            model.deleteRule(id: rule.id)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 26)
                }
                .controlSize(.small)
            }
        }
    }

    private var filterSummary: String {
        var parts: [String] = []
        if let days = rule.filter.olderThanDays { parts.append("older than \(days)d") }
        if let size = rule.filter.minimumSize { parts.append("\(ByteCountFormatter.relief.string(fromByteCount: size))+") }
        if !rule.filter.extensions.isEmpty { parts.append(rule.filter.extensions.sorted().joined(separator: ", ")) }
        if !rule.filter.categories.isEmpty { parts.append(rule.filter.categories.map(\.displayName).sorted().joined(separator: ", ")) }
        return parts.isEmpty ? "All matching files" : parts.joined(separator: " · ")
    }
}

private enum RuleScheduleKind: String, CaseIterable, Identifiable {
    case manual = "Manual"
    case hourly = "Hourly"
    case daily = "Daily"
    case weekly = "Weekly"
    case monthly = "Monthly"
    case interval = "Interval"
    var id: String { rawValue }
}

private struct RuleEditorSheet: View {
    @Environment(ReliefAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let existingRule: CleanupRule?

    @State private var name: String
    @State private var roots: [FileLocation]
    @State private var minimumSizeMB: Int
    @State private var maximumSizeMB: Int
    @State private var olderThanDays: Int
    @State private var extensionsText: String
    @State private var selectedCategories: Set<FileCategory>
    @State private var nameContains: String
    @State private var pathContains: String
    @State private var regularExpression: String
    @State private var includeHidden: Bool
    @State private var action: CleanupAction
    @State private var scheduleKind: RuleScheduleKind
    @State private var hour: Int
    @State private var minute: Int
    @State private var weekday: Int
    @State private var day: Int
    @State private var intervalMinutes: Int
    @State private var runOnBattery: Bool
    @State private var runInLowPowerMode: Bool
    @State private var maximumItems: Int
    @State private var maximumGB: Int

    init(existingRule: CleanupRule?) {
        self.existingRule = existingRule
        let rule = existingRule ?? CleanupRule(name: "", roots: [], filter: CleanupFilter())
        let scheduleState = Self.scheduleState(rule.schedule)
        _name = State(initialValue: rule.name)
        _roots = State(initialValue: rule.roots)
        _minimumSizeMB = State(initialValue: Int((rule.filter.minimumSize ?? 0) / 1_000_000))
        _maximumSizeMB = State(initialValue: Int((rule.filter.maximumSize ?? 0) / 1_000_000))
        _olderThanDays = State(initialValue: rule.filter.olderThanDays ?? 30)
        _extensionsText = State(initialValue: rule.filter.extensions.sorted().joined(separator: ", "))
        _selectedCategories = State(initialValue: rule.filter.categories)
        _nameContains = State(initialValue: rule.filter.nameContains ?? "")
        _pathContains = State(initialValue: rule.filter.pathContains ?? "")
        _regularExpression = State(initialValue: rule.filter.regularExpression ?? "")
        _includeHidden = State(initialValue: rule.filter.includeHidden)
        _action = State(initialValue: rule.action)
        _scheduleKind = State(initialValue: scheduleState.kind)
        _hour = State(initialValue: scheduleState.hour)
        _minute = State(initialValue: scheduleState.minute)
        _weekday = State(initialValue: scheduleState.weekday)
        _day = State(initialValue: scheduleState.day)
        _intervalMinutes = State(initialValue: scheduleState.intervalMinutes)
        _runOnBattery = State(initialValue: rule.runOnBattery)
        _runInLowPowerMode = State(initialValue: rule.runInLowPowerMode)
        _maximumItems = State(initialValue: rule.limits.maximumItems)
        _maximumGB = State(initialValue: max(Int(rule.limits.maximumBytes / 1_000_000_000), 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(existingRule == nil ? "New Cleanup Rule" : "Edit Cleanup Rule")
                    .font(.title2.weight(.semibold))
                Text("Every run is bounded, verified against current metadata, and restricted to selected roots.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    editorSection("Rule", symbol: "slider.horizontal.3") {
                        fieldRow("Name") {
                            TextField("Old downloads", text: $name)
                                .textFieldStyle(.roundedBorder)
                        }
                        fieldRow("Root") {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Button("Choose Folder…") {
                                        if let root = model.chooseRuleRoot(), !roots.contains(where: { $0.path == root.path }) {
                                            roots.append(root)
                                        }
                                    }
                                    if !roots.isEmpty {
                                        Button("Clear") { roots.removeAll() }
                                    }
                                }
                                ForEach(roots) { root in
                                    Text(root.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }

                    editorSection("Filters", symbol: "line.3.horizontal.decrease.circle") {
                        fieldRow("Age") {
                            HStack {
                                Stepper("Older than \(olderThanDays) days", value: $olderThanDays, in: 0...3_650)
                                Text("0 disables")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        fieldRow("Size") {
                            HStack {
                                Stepper("Minimum \(minimumSizeMB) MB", value: $minimumSizeMB, in: 0...1_000_000, step: 50)
                                Stepper("Maximum \(maximumSizeMB) MB", value: $maximumSizeMB, in: 0...1_000_000, step: 100)
                            }
                        }
                        fieldRow("Extensions") {
                            TextField("dmg, zip, xip", text: $extensionsText)
                                .textFieldStyle(.roundedBorder)
                        }
                        fieldRow("Kinds") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading, spacing: 7) {
                                ForEach(FileCategory.allCases.filter { $0 != .folder }) { category in
                                    Toggle(
                                        category.displayName,
                                        isOn: Binding(
                                            get: { selectedCategories.contains(category) },
                                            set: { selected in
                                                if selected { selectedCategories.insert(category) }
                                                else { selectedCategories.remove(category) }
                                            }
                                        )
                                    )
                                    .toggleStyle(.checkbox)
                                }
                            }
                        }
                        fieldRow("Name contains") {
                            TextField("Optional", text: $nameContains)
                                .textFieldStyle(.roundedBorder)
                        }
                        fieldRow("Path contains") {
                            TextField("Optional", text: $pathContains)
                                .textFieldStyle(.roundedBorder)
                        }
                        fieldRow("Name regex") {
                            TextField("Optional regular expression", text: $regularExpression)
                                .textFieldStyle(.roundedBorder)
                        }
                        fieldRow("Visibility") {
                            Toggle("Include hidden files", isOn: $includeHidden)
                                .toggleStyle(.checkbox)
                        }
                    }

                    editorSection("Action & Limits", symbol: "checkmark.shield") {
                        fieldRow("Action") {
                            Picker("Action", selection: $action) {
                                ForEach(CleanupAction.allCases) { action in
                                    Text(action.displayName).tag(action)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        fieldRow("Run cap") {
                            HStack {
                                Stepper("Maximum \(maximumItems) items", value: $maximumItems, in: 1...100_000, step: 100)
                                Stepper("Maximum \(maximumGB) GB", value: $maximumGB, in: 1...10_000)
                            }
                        }
                    }

                    editorSection("Schedule", symbol: "calendar") {
                        fieldRow("Frequency") {
                            Picker("Frequency", selection: $scheduleKind) {
                                ForEach(RuleScheduleKind.allCases) { kind in
                                    Text(kind.rawValue).tag(kind)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        scheduleControls
                        fieldRow("Power") {
                            HStack(spacing: 18) {
                                Toggle("Run on battery", isOn: $runOnBattery)
                                    .toggleStyle(.checkbox)
                                Toggle("Run in Low Power Mode", isOn: $runInLowPowerMode)
                                    .toggleStyle(.checkbox)
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(action == .moveToTrash ? "Files move to Trash; Relief never empties it." : "Review-only rules never change files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                Button(existingRule == nil ? "Create" : "Save") {
                    save()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || roots.isEmpty)
            }
        }
        .padding(22)
        .frame(
            minWidth: 620,
            idealWidth: 790,
            maxWidth: 790,
            minHeight: 520,
            idealHeight: 720,
            maxHeight: 760
        )
    }

    @ViewBuilder
    private var scheduleControls: some View {
        switch scheduleKind {
        case .manual:
            EmptyView()
        case .hourly:
            fieldRow("Time") {
                Stepper("At minute \(minute)", value: $minute, in: 0...59)
            }
        case .daily:
            fieldRow("Time") { timeControls }
        case .weekly:
            fieldRow("Time") {
                HStack {
                    Picker("Weekday", selection: $weekday) {
                        ForEach(1...7, id: \.self) { value in
                            Text(Calendar.current.weekdaySymbols[value - 1]).tag(value)
                        }
                    }
                    .frame(width: 145)
                    timeControls
                }
            }
        case .monthly:
            fieldRow("Time") {
                HStack {
                    Stepper("Day \(day)", value: $day, in: 1...28)
                    timeControls
                }
            }
        case .interval:
            fieldRow("Interval") {
                Stepper("Every \(intervalMinutes) minutes", value: $intervalMinutes, in: 15...10_080, step: 15)
            }
        }
    }

    private var timeControls: some View {
        HStack {
            Stepper("Hour \(hour)", value: $hour, in: 0...23)
            Stepper("Minute \(minute)", value: $minute, in: 0...59)
        }
    }

    private func editorSection<Content: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.headline)
            Divider()
            content()
        }
        .padding(14)
        .background(ReliefTheme.badge.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ReliefTheme.border))
    }

    private func fieldRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 115, alignment: .trailing)
                .padding(.top, 4)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func save() {
        let extensions = Set(
            extensionsText
                .split(whereSeparator: { $0 == "," || $0.isWhitespace })
                .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
                .filter { !$0.isEmpty }
        )
        let filter = CleanupFilter(
            minimumSize: minimumSizeMB > 0 ? Int64(minimumSizeMB) * 1_000_000 : nil,
            maximumSize: maximumSizeMB > 0 ? Int64(maximumSizeMB) * 1_000_000 : nil,
            olderThanDays: olderThanDays > 0 ? olderThanDays : nil,
            extensions: extensions,
            categories: selectedCategories,
            nameContains: nameContains.nilIfBlank,
            pathContains: pathContains.nilIfBlank,
            regularExpression: regularExpression.nilIfBlank,
            includeHidden: includeHidden,
            includePackages: false
        )
        let now = Date()
        let rule = CleanupRule(
            id: existingRule?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            isEnabled: existingRule?.isEnabled ?? true,
            roots: roots,
            filter: filter,
            action: action,
            schedule: selectedSchedule,
            catchUpMissedRuns: true,
            runOnBattery: runOnBattery,
            runInLowPowerMode: runInLowPowerMode,
            limits: CleanupLimits(
                maximumItems: maximumItems,
                maximumBytes: Int64(maximumGB) * 1_000_000_000
            ),
            createdAt: existingRule?.createdAt ?? now,
            updatedAt: now,
            lastRunAt: existingRule?.lastRunAt
        )
        model.saveRule(rule)
    }

    private var selectedSchedule: RuleSchedule {
        switch scheduleKind {
        case .manual: .manual
        case .hourly: .hourly(minute: minute)
        case .daily: .daily(hour: hour, minute: minute)
        case .weekly: .weekly(weekday: weekday, hour: hour, minute: minute)
        case .monthly: .monthly(day: day, hour: hour, minute: minute)
        case .interval: .interval(minutes: intervalMinutes)
        }
    }

    private static func scheduleState(_ schedule: RuleSchedule) -> (
        kind: RuleScheduleKind,
        hour: Int,
        minute: Int,
        weekday: Int,
        day: Int,
        intervalMinutes: Int
    ) {
        switch schedule {
        case .manual: (.manual, 10, 0, 1, 1, 60)
        case let .hourly(minute): (.hourly, 10, minute, 1, 1, 60)
        case let .daily(hour, minute): (.daily, hour, minute, 1, 1, 60)
        case let .weekly(weekday, hour, minute): (.weekly, hour, minute, weekday, 1, 60)
        case let .monthly(day, hour, minute): (.monthly, hour, minute, 1, day, 60)
        case let .interval(minutes): (.interval, 10, 0, 1, 1, minutes)
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
