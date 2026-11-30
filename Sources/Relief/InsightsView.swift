import ReliefCore
import SwiftUI

struct InsightsView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        PageScaffold(
            title: "Insights",
            subtitle: "Large, old, duplicated, and unusually concentrated storage",
            actions: {
                Button {
                    model.findDuplicates()
                } label: {
                    Label(model.isFindingDuplicates ? "Hashing…" : "Find Duplicates", systemImage: "doc.on.doc")
                }
                .disabled(!model.hasSelectedScan || model.isFindingDuplicates)
                .buttonStyle(.borderedProminent)
            }
        ) {
            if !model.hasSelectedScan {
                EmptyWorkspace(
                    symbol: "sparkles.rectangle.stack",
                    title: "Scan required",
                    message: "Open a scan to calculate local storage insights.",
                    actionTitle: "New Scan…",
                    action: model.chooseAndScan
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                    StatPanel(
                        title: "Largest file",
                        value: model.largestFiles.first.map {
                            ByteCountFormatter.relief.string(fromByteCount: $0.effectiveSize)
                        } ?? "—",
                        detail: model.largestFiles.first?.name,
                        symbol: "arrow.up.right.square.fill",
                        tint: .red
                    )
                    StatPanel(
                        title: "Old large files",
                        value: model.staleLargeFiles.count.formatted(),
                        detail: "Over 6 months · 100 MB+",
                        symbol: "clock.badge.exclamationmark",
                        tint: .orange
                    )
                    StatPanel(
                        title: "File categories",
                        value: model.categorySummaries.count.formatted(),
                        detail: model.categorySummaries.first?.category.displayName,
                        symbol: "chart.bar.fill",
                        tint: .blue
                    )
                    StatPanel(
                        title: "Duplicate reclaim",
                        value: ByteCountFormatter.relief.string(
                            fromByteCount: model.duplicateGroups.reduce(0) { $0 + $1.reclaimableSize }
                        ),
                        detail: model.duplicateProgress.isEmpty ? "Not analyzed" : model.duplicateProgress,
                        symbol: "doc.on.doc.fill",
                        tint: .purple
                    )
                }

                SectionHeader(
                    title: "Largest Files",
                    subtitle: "Content is not opened or uploaded; these results come from scan metadata."
                )
                ReliefCard {
                    VStack(spacing: 0) {
                        ForEach(model.largestFiles.prefix(12)) { entry in
                            InsightFileRow(entry: entry)
                            if entry.id != model.largestFiles.prefix(12).last?.id { Divider() }
                        }
                    }
                }

                SectionHeader(
                    title: "Byte-identical Duplicates",
                    subtitle: "Relief uses a quick first/last-block pass before hashing full candidate files."
                )
                if model.isFindingDuplicates {
                    ReliefCard {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Verifying duplicate contents")
                                    .font(.headline)
                                Text(model.duplicateProgress)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if model.duplicateGroups.isEmpty {
                    ReliefCard {
                        HStack {
                            Image(systemName: "doc.on.doc")
                                .foregroundStyle(.secondary)
                            Text(model.duplicateProgress.isEmpty ? "Run duplicate analysis when you need it; ordinary scans never hash file contents." : model.duplicateProgress)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Analyze") { model.findDuplicates() }
                                .buttonStyle(.bordered)
                        }
                    }
                } else {
                    ForEach(model.duplicateGroups.prefix(20)) { group in
                        DuplicateGroupCard(group: group)
                    }
                }

                SectionHeader(title: "Storage by Type")
                ReliefCard {
                    VStack(spacing: 12) {
                        let total = model.categorySummaries.reduce(0) { $0 + $1.size }
                        ForEach(model.categorySummaries) { summary in
                            HStack(spacing: 12) {
                                Image(systemName: summary.category.symbol)
                                    .foregroundStyle(ReliefTheme.color(for: summary.category))
                                    .frame(width: 20)
                                Text(summary.category.displayName)
                                    .frame(width: 105, alignment: .leading)
                                SizeBar(
                                    value: summary.size,
                                    total: total,
                                    color: ReliefTheme.color(for: summary.category)
                                )
                                .frame(maxWidth: .infinity)
                                Text(ByteCountFormatter.relief.string(fromByteCount: summary.size))
                                    .monospacedDigit()
                                    .frame(width: 90, alignment: .trailing)
                            }
                            .font(.caption)
                        }
                    }
                }
            }
        }
    }
}

private struct InsightFileRow: View {
    @Environment(ReliefAppModel.self) private var model
    var entry: FileEntry

    var body: some View {
        HStack(spacing: 10) {
            EntryIcon(entry: entry)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.subheadline.weight(.medium))
                Text(entry.parentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(entry.modifiedAt?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize))
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .frame(width: 90, alignment: .trailing)
            Button {
                model.reveal(entry)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reveal \(entry.name) in Finder")
            .help("Reveal in Finder")
        }
        .padding(.vertical, 8)
    }
}

private struct DuplicateGroupCard: View {
    @Environment(ReliefAppModel.self) private var model
    var group: DuplicateGroup

    var body: some View {
        ReliefCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("\(group.paths.count) identical files", systemImage: "doc.on.doc.fill")
                        .font(.headline)
                    Spacer()
                    StateBadge(
                        text: "\(ByteCountFormatter.relief.string(fromByteCount: group.reclaimableSize)) reclaimable",
                        color: .purple
                    )
                }
                ForEach(group.paths, id: \.self) { path in
                    HStack {
                        Text(path)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            model.reveal(path: path)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reveal \(URL(fileURLWithPath: path).lastPathComponent) in Finder")
                        .help("Reveal in Finder")
                    }
                }
            }
        }
    }
}
