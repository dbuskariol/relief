import ReliefCore
import SwiftUI

struct ExploreView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Explore")
                        .font(.system(size: 25, weight: .semibold, design: .rounded))
                    if let snapshot = model.selectedSnapshot {
                        Text("\(snapshot.fileCount.formatted()) files · \(ByteCountFormatter.relief.string(fromByteCount: snapshot.totalSize))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Open a saved scan or start a new one")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("View", selection: $model.exploreViewMode) {
                    ForEach(ExploreViewMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 390)
                Button {
                    model.chooseAndScan()
                } label: {
                    Label("New Scan", systemImage: "viewfinder")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            if model.selectedSnapshot == nil {
                EmptyWorkspace(
                    symbol: "square.grid.3x3",
                    title: "No scan open",
                    message: "Start a scan or open one from Dashboard to explore it.",
                    actionTitle: "New Scan…",
                    action: model.chooseAndScan
                )
                .padding(24)
            } else {
                VStack(spacing: 0) {
                    exploreToolbar
                    Divider()
                    HSplitView {
                        exploreContent
                            .frame(minWidth: 500)
                        if let entry = model.selectedEntry {
                            EntryInspector(entry: entry)
                                .frame(minWidth: 245, idealWidth: 280, maxWidth: 340)
                        }
                    }
                }
            }
        }
        .background(ReliefTheme.background)
    }

    private var exploreToolbar: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Button {
                model.navigateUp()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(model.selectedSnapshot?.rootPath == model.focus)
            .help("Up One Folder")

            BreadcrumbView()
                .frame(maxWidth: .infinity, alignment: .leading)

            Picker("Type", selection: $model.categoryFilter) {
                Text("All Types").tag(FileCategory?.none)
                ForEach(FileCategory.allCases.filter { $0 != .folder }) { category in
                    Text(category.displayName).tag(Optional(category))
                }
            }
            .frame(width: 135)

            TextField("Search this scan", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .accessibilityLabel("Search scan")
            if model.isSearching {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var exploreContent: some View {
        switch model.exploreViewMode {
        case .treemap:
            TreemapView(
                entries: model.visibleEntries,
                selectedID: model.selectedEntryID,
                onSelect: { model.selectedEntryID = $0.id },
                onOpen: model.navigate
            )
            .padding(14)
        case .list:
            FileListView(entries: model.visibleEntries)
        case .types:
            TypeBreakdownView(summaries: model.categorySummaries)
        case .age:
            AgeBreakdownView(buckets: model.ageBuckets)
        }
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
                    }
                    Button(part.title) {
                        model.focusPath = part.path
                        model.searchText = ""
                        model.selectedEntryID = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(part.path == model.focus ? .semibold : .regular))
                }
            }
        }
    }

    private var parts: [BreadcrumbPart] {
        guard let snapshot = model.selectedSnapshot else { return [] }
        let root = snapshot.rootPath
        var result = [BreadcrumbPart(
            path: root,
            title: snapshot.displayName
        )]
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

    var body: some View {
        @Bindable var model = model
        Table(entries, selection: $model.selectedEntryID) {
            TableColumn("Name") { entry in
                HStack(spacing: 7) {
                    EntryIcon(entry: entry)
                    if entry.isDirectory {
                        Button(entry.name) {
                            model.navigate(to: entry)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(entry.name)
                    }
                }
                .contextMenu {
                    Button("Open") { model.open(entry) }
                    Button("Reveal in Finder") { model.reveal(entry) }
                    if !entry.isDirectory {
                        Divider()
                        Button("Add to Cleanup") { model.cleanupSelection.insert(entry.id) }
                    }
                }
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

private struct TypeBreakdownView: View {
    var summaries: [CategorySummary]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                let total = summaries.reduce(0) { $0 + $1.size }
                ForEach(summaries) { summary in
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
            }
            .padding(18)
        }
    }
}

private struct AgeBreakdownView: View {
    var buckets: [AgeBucket]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                let total = buckets.reduce(0) { $0 + $1.size }
                ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                    ReliefCard {
                        HStack(spacing: 14) {
                            Image(systemName: "clock.fill")
                                .foregroundStyle(ageColor(index))
                                .frame(width: 34, height: 34)
                                .background(ageColor(index).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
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
                                }
                                SizeBar(value: bucket.size, total: total, color: ageColor(index))
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func ageColor(_ index: Int) -> Color {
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
                    model.selectedEntryID = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help("Close Inspector")
            }
            Divider()
            InspectorRow(title: "On disk", value: ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize))
            InspectorRow(title: "Logical", value: ByteCountFormatter.relief.string(fromByteCount: entry.logicalSize))
            if entry.isDirectory {
                InspectorRow(title: "Files", value: entry.descendantFileCount.formatted())
            }
            InspectorRow(title: "Modified", value: entry.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")
            InspectorRow(title: "Created", value: entry.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")
            VStack(alignment: .leading, spacing: 4) {
                Text("Path")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(entry.path)
                    .font(.caption)
                    .textSelection(.enabled)
            }
            Spacer()
            HStack {
                Button("Open") { model.open(entry) }
                Button("Reveal") { model.reveal(entry) }
            }
            if !entry.isDirectory {
                Button {
                    model.cleanupSelection.insert(entry.id)
                    model.selectedSection = .cleanup
                } label: {
                    Label("Add to Cleanup", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .background(ReliefTheme.raised.opacity(0.5))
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
