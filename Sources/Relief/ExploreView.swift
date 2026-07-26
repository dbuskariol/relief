import ReliefCore
import SwiftUI

struct ExploreView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            WorkspaceHeader(title: "Explore", subtitle: exploreSubtitle) {
                Button {
                    model.chooseAndScan()
                } label: {
                    Label("New Scan", systemImage: "viewfinder")
                }
            }
            Divider()

            if model.isLoadingSnapshot {
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Opening saved scan…")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            } else if !model.hasSelectedScan {
                EmptyWorkspace(
                    symbol: "square.grid.3x3",
                    title: "No scan open",
                    message: "Start a scan or open one from Dashboard to explore it.",
                    actionTitle: "New Scan…",
                    action: model.chooseAndScan
                )
            } else {
                VStack(spacing: 0) {
                    exploreToolbar
                    Divider()
                    exploreContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(ReliefTheme.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Explore")
        .toolbar {
            ToolbarItem {
                Picker("View", selection: $model.exploreViewMode) {
                    ForEach(ExploreViewMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minWidth: 240, idealWidth: 350, maxWidth: 350)
                .reliefTooltip("Choose how files in the current folder are visualized.")
            }
        }
        .inspector(isPresented: $model.isInspectorPresented) {
            Group {
                if let entry = model.informationEntry {
                    EntryInspector(entry: entry)
                } else {
                    ProgressView("Loading Info…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 300, max: 360)
        }
    }

    private var exploreSubtitle: String {
        if let metadata = model.currentScanMetadata {
            return "\(metadata.fileCount.formatted()) files · \(ByteCountFormatter.relief.string(fromByteCount: metadata.totalSize))"
        }
        return "Open a saved scan or start a new one."
    }

    private var exploreToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                navigationControls
                filterControls(includesSearchStatus: true)
            }
            VStack(spacing: 8) {
                navigationControls
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    filterControls(includesSearchStatus: false)
                }
                searchStatus
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var navigationControls: some View {
        HStack(spacing: 10) {
            Button {
                model.navigateUp()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(model.currentScanMetadata?.rootPath == model.focus)
            .reliefAccessibleControl("Up One Folder", help: "Show the parent folder in every Explore view.")

            BreadcrumbView()
                .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func filterControls(includesSearchStatus: Bool) -> some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            if let period = model.activityFilter {
                Button {
                    model.activityFilter = nil
                } label: {
                    Label(period.title, systemImage: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .reliefTooltip("Clear the \(period.title.lowercased()) activity filter.")
            }

            Button {
                model.isInspectorPresented.toggle()
            } label: {
                Image(systemName: model.isInspectorPresented ? "info.circle.fill" : "info.circle")
            }
            .disabled(model.informationEntry == nil)
            .reliefAccessibleControl(
                model.isInspectorPresented ? "Hide Info" : "Show Info",
                help: "Show details for the selected item or current folder."
            )

            Picker("Type", selection: $model.categoryFilter) {
                Text("All Types").tag(FileCategory?.none)
                ForEach(FileCategory.allCases.filter { $0 != .folder }) { category in
                    Text(category.displayName).tag(Optional(category))
                }
            }
            .frame(minWidth: 105, idealWidth: 135, maxWidth: 135)
            .reliefTooltip("Filter this folder and its descendants by file type.")

            TextField("Search this folder", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, idealWidth: 220, maxWidth: 220)
                .accessibilityLabel("Search current folder")
            if includesSearchStatus {
                searchStatus
            }
        }
    }

    @ViewBuilder
    private var searchStatus: some View {
        if model.isSearching {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Searching")
        } else if model.searchResultsTruncated {
            HStack(spacing: 8) {
                Text("Top \(model.searchResults.count.formatted()) matches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Refine the folder, type, activity, size, or text filters to narrow these results.")
                if model.canLoadMoreSearchResults {
                    Button("Show More") {
                        model.loadMoreSearchResults()
                    }
                    .buttonStyle(.borderless)
                    .help("Load the next 250 matching items.")
                }
            }
        }
    }

    @ViewBuilder
    private var exploreContent: some View {
        switch model.exploreViewMode {
        case .treemap:
            TreemapView(
                entries: model.visibleEntries,
                selectedID: model.selectedEntryID,
                onActivate: model.navigate
            )
            .padding(14)
        case .list:
            FileListView(entries: model.visibleEntries)
        case .types:
            if let category = model.categoryFilter {
                FacetResultsView(
                    title: category.displayName,
                    subtitle: "Within \(focusDisplayName)",
                    symbol: category.symbol,
                    tint: ReliefTheme.color(for: category),
                    entries: model.visibleEntries,
                    clear: { model.categoryFilter = nil }
                )
            } else {
                TypeBreakdownView(
                    summaries: model.scopeCategorySummaries,
                    isLoading: model.isAnalyzingScope
                )
            }
        case .activity:
            if let period = model.activityFilter {
                FacetResultsView(
                    title: period.title,
                    subtitle: "Modified within \(focusDisplayName)",
                    symbol: "clock.arrow.circlepath",
                    tint: activityColor(period),
                    entries: model.visibleEntries,
                    clear: { model.activityFilter = nil }
                )
            } else {
                ActivityBreakdownView(
                    buckets: model.scopeActivityBuckets,
                    isLoading: model.isAnalyzingScope
                )
            }
        }
    }

    private var focusDisplayName: String {
        guard let metadata = model.currentScanMetadata else { return "this folder" }
        if model.focus == metadata.rootPath {
            return metadata.displayName
        }
        return URL(fileURLWithPath: model.focus).lastPathComponent
    }

    private func activityColor(_ period: FileActivityPeriod) -> Color {
        let colors: [Color] = [.mint, .cyan, .blue, .orange, .red]
        return colors[FileActivityPeriod.allCases.firstIndex(of: period) ?? 0]
    }
}

private struct BreadcrumbPart: Identifiable {
    var path: String
    var title: String
    var id: String { path }
}

private struct BreadcrumbView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(parts) { part in
                    if part.id != parts.first?.id {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Button(part.title) {
                        model.navigate(toPath: part.path)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(part.path == model.focus ? .semibold : .regular))
                    .foregroundStyle(part.path == model.focus ? .primary : .secondary)
                    .reliefTooltip(
                        part.path == model.focus
                            ? "Current folder"
                            : "Show \(part.title) in every Explore view."
                    )
                }
            }
        }
        .accessibilityLabel("Current folder path")
    }

    private var parts: [BreadcrumbPart] {
        guard let metadata = model.currentScanMetadata else { return [] }
        let root = metadata.rootPath
        var result = [BreadcrumbPart(path: root, title: metadata.displayName)]
        guard model.focus != root else { return result }
        let suffix = model.focus.dropFirst(root.count).split(separator: "/")
        var path = root
        for component in suffix {
            path = URL(fileURLWithPath: path).appendingPathComponent(String(component)).path
            result.append(BreadcrumbPart(path: path, title: String(component)))
        }
        return result
    }
}

private struct FileListView: View {
    @Environment(ReliefAppModel.self) private var model
    var entries: [FileEntry]
    @State private var hoveredEntryID: UUID?

    var body: some View {
        if entries.isEmpty, !model.isSearching {
            ContentUnavailableView(
                "No Matching Items",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text("Change the active filters or choose another folder.")
            )
        } else {
            Table(entries, selection: selection) {
                TableColumn("Name") { entry in
                    HStack(spacing: 7) {
                        EntryIcon(entry: entry)
                        Text(entry.name)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if entry.isDirectory {
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .onHover { isHovering in
                        if isHovering {
                            hoveredEntryID = entry.id
                        } else if hoveredEntryID == entry.id {
                            hoveredEntryID = nil
                        }
                    }
                    .contextMenu {
                        if entry.isDirectory {
                            Button("Open in Relief") { model.navigate(to: entry) }
                        }
                        Button("Show Info") { model.showInformation(for: entry) }
                        Button(entry.isDirectory ? "Open in Finder" : "Open") { model.open(entry) }
                        Button("Reveal in Finder") { model.reveal(entry) }
                        if !entry.isDirectory {
                            Divider()
                            Button("Add to Cleanup") { model.addToCleanup(entry) }
                        }
                    }
                    .reliefTooltip(
                        entryTooltip(entry),
                        isEnabled: hoveredEntryID == entry.id
                    )
                }
                .width(min: 240, ideal: 410)
                TableColumn("Size") { entry in
                    Text(ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize))
                        .monospacedDigit()
                }
                .width(min: 85, ideal: 105)
                TableColumn("Files") { entry in
                    Text(entry.isDirectory ? entry.descendantFileCount.formatted() : "—")
                        .monospacedDigit()
                }
                .width(70)
                TableColumn("Kind") { entry in
                    Text(entry.category.displayName)
                }
                .width(90)
                TableColumn("Modified") { entry in
                    Text(entry.modifiedAt?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                }
                .width(100)
            }
            .alternatingRowBackgrounds(.enabled)
        }
    }

    private var selection: Binding<UUID?> {
        Binding(
            get: { model.selectedEntryID },
            set: { id in
                guard let id,
                      let entry = entries.first(where: { $0.id == id })
                else {
                    model.selectedEntryID = id
                    return
                }
                model.navigate(to: entry)
            }
        )
    }

    private func entryTooltip(_ entry: FileEntry) -> String {
        let size = ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize)
        if entry.isDirectory {
            return "\(entry.name) · \(size) · \(entry.descendantFileCount.formatted()) files\nClick to open in Relief."
        }
        return "\(entry.name) · \(size)\nClick to select, then choose Info for details."
    }
}

private struct FacetResultsView: View {
    var title: String
    var subtitle: String
    var symbol: String
    var tint: Color
    var entries: [FileEntry]
    var clear: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text("\(entries.count.formatted()) matching items · \(subtitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show Overview", action: clear)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .background(.bar)
            Divider()
            FileListView(entries: entries)
        }
    }
}

private struct TypeBreakdownView: View {
    @Environment(ReliefAppModel.self) private var model
    var summaries: [CategorySummary]
    var isLoading: Bool

    var body: some View {
        if isLoading {
            ProgressView("Analyzing file types…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if summaries.isEmpty {
            ContentUnavailableView(
                "No Files in This Folder",
                systemImage: "doc",
                description: Text("Choose another folder from the breadcrumb.")
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    let total = summaries.reduce(0) { $0 + $1.size }
                    ForEach(summaries) { summary in
                        Button {
                            model.categoryFilter = summary.category
                        } label: {
                            ReliefCard {
                                HStack(spacing: 13) {
                                    Image(systemName: summary.category.symbol)
                                        .foregroundStyle(ReliefTheme.color(for: summary.category))
                                        .frame(width: 34, height: 34)
                                        .background(
                                            ReliefTheme.color(for: summary.category).opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 8)
                                        )
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            Text(summary.category.displayName)
                                                .font(.headline)
                                            Spacer()
                                            Text(ByteCountFormatter.relief.string(fromByteCount: summary.size))
                                                .font(.headline)
                                                .monospacedDigit()
                                            Text("· \(summary.fileCount.formatted())")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Image(systemName: "chevron.forward")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        SizeBar(
                                            value: summary.size,
                                            total: total,
                                            color: ReliefTheme.color(for: summary.category)
                                        )
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .reliefTooltip(
                            "Show \(summary.fileCount.formatted()) \(summary.category.displayName.lowercased()) in this folder and its descendants."
                        )
                    }
                }
                .padding(18)
            }
        }
    }
}

private struct ActivityBreakdownView: View {
    @Environment(ReliefAppModel.self) private var model
    var buckets: [AgeBucket]
    var isLoading: Bool

    var body: some View {
        if isLoading {
            ProgressView("Analyzing file activity…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    let total = buckets.reduce(0) { $0 + $1.size }
                    ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                        Button {
                            model.activityFilter = bucket.period
                        } label: {
                            ReliefCard {
                                HStack(spacing: 14) {
                                    Image(systemName: "clock.fill")
                                        .foregroundStyle(activityColor(index))
                                        .frame(width: 34, height: 34)
                                        .background(
                                            activityColor(index).opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 8)
                                        )
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            Text(bucket.title)
                                                .font(.headline)
                                            Spacer()
                                            Text(ByteCountFormatter.relief.string(fromByteCount: bucket.size))
                                                .font(.headline)
                                                .monospacedDigit()
                                            Text("· \(bucket.fileCount.formatted())")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Image(systemName: "chevron.forward")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        SizeBar(value: bucket.size, total: total, color: activityColor(index))
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(bucket.fileCount == 0)
                        .opacity(bucket.fileCount == 0 ? 0.55 : 1)
                        .reliefTooltip(
                            "Show \(bucket.fileCount.formatted()) files modified in \(bucket.title.lowercased())."
                        )
                    }
                }
                .padding(18)
            }
        }
    }

    private func activityColor(_ index: Int) -> Color {
        [.mint, .cyan, .blue, .orange, .red][min(index, 4)]
    }
}

private struct EntryInspector: View {
    @Environment(ReliefAppModel.self) private var model
    var entry: FileEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                EntryIcon(entry: entry)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text(entry.category.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.isInspectorPresented = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .reliefAccessibleControl("Close Inspector")
            }
            Divider()
            InspectorRow(
                title: "On disk",
                value: ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize)
            )
            InspectorRow(
                title: "Logical",
                value: ByteCountFormatter.relief.string(fromByteCount: entry.logicalSize)
            )
            if entry.isDirectory {
                InspectorRow(title: "Files", value: entry.descendantFileCount.formatted())
            }
            InspectorRow(
                title: "Modified",
                value: entry.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown"
            )
            InspectorRow(
                title: "Created",
                value: entry.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown"
            )
            VStack(alignment: .leading, spacing: 4) {
                Text("Path")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(entry.path)
                    .font(.caption)
                    .textSelection(.enabled)
            }
            Spacer()
            if entry.isDirectory {
                Button {
                    model.navigate(to: entry)
                } label: {
                    Label("Open in Relief", systemImage: "arrow.forward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            HStack {
                Button(entry.isDirectory ? "Open in Finder" : "Open") { model.open(entry) }
                Button("Reveal") { model.reveal(entry) }
            }
            if !entry.isDirectory {
                Button {
                    model.addToCleanup(entry)
                    model.selectedSection = .cleanup
                } label: {
                    Label("Add to Cleanup", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }
}

private struct InspectorRow: View {
    var title: String
    var value: String

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.caption)
    }
}
