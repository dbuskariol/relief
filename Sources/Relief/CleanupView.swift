import ReliefCore
import SwiftUI

struct CleanupView: View {
    @Environment(ReliefAppModel.self) private var model
    @State private var visibleLimit = CleanupPresentation.pageSize

    var body: some View {
        @Bindable var model = model
        let now = Date()
        let entries = cleanupEntries
        let suggestedEntryIDs = Set(entries.lazy.filter { isSuggested($0, now: now) }.map(\.id))
        VStack(spacing: 0) {
            WorkspaceHeader(
                title: "Cleanup",
                subtitle: "Review files, then move them to Trash with one recoverable action."
            ) {
                if !model.cleanupSelection.isEmpty {
                    HStack(spacing: 12) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(ByteCountFormatter.relief.string(fromByteCount: model.totalSelectedCleanupSize))
                                .font(.headline)
                                .monospacedDigit()
                            Text("\(model.cleanupSelection.count.formatted()) selected")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            model.stageSelectedCleanup()
                        } label: {
                            Label("Move to Trash", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                }
            }
            Divider()

            if !model.hasSelectedScan {
                EmptyWorkspace(
                    symbol: "eraser.line.dashed",
                    title: "No scan open",
                    message: "Cleanup starts from a scan so Relief can verify size and modification time again before moving anything.",
                    actionTitle: "New Scan…",
                    action: model.chooseAndScan
                )
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Label(
                            "Nothing is permanently deleted. Selected files go to the macOS Trash.",
                            systemImage: "checkmark.shield"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("Select suggested") {
                            model.cleanupSelection = suggestedEntryIDs
                        }
                        .disabled(suggestedEntryIDs.isEmpty)
                        Button("Clear") {
                            model.cleanupSelection.removeAll()
                        }
                        .disabled(model.cleanupSelection.isEmpty)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    Divider()

                    if cleanupEntries.isEmpty {
                        EmptyWorkspace(
                            symbol: "checkmark.circle",
                            title: "No large files in this scan",
                            message: "Relief shows cleanup candidates of at least 1 MB here. Use Explore for smaller files."
                        )
                        .padding(20)
                    } else {
                        VStack(spacing: 0) {
                            Table(visibleCleanupEntries, selection: $model.cleanupSelection) {
                                TableColumn("Name") { entry in
                                    HStack(spacing: 7) {
                                        EntryIcon(entry: entry)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                            Text(entry.parentPath)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    .contextMenu {
                                        Button("Reveal in Finder") { model.reveal(entry) }
                                        Button("Open") { model.open(entry) }
                                    }
                                }
                                .width(min: 280, ideal: 520)
                                TableColumn("Reason") { entry in
                                    Text(reason(for: entry, now: now))
                                        .foregroundStyle(
                                            suggestedEntryIDs.contains(entry.id) ? .orange : .secondary
                                        )
                                }
                                .width(min: 130, ideal: 180)
                                TableColumn("Modified") { entry in
                                    Text(entry.modifiedAt?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                                }
                                .width(105)
                                TableColumn("Size") { entry in
                                    Text(ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize))
                                        .monospacedDigit()
                                }
                                .width(90)
                            }

                            if visibleCleanupEntries.count < cleanupEntries.count {
                                Divider()
                                HStack {
                                    Text(
                                        "Showing \(visibleCleanupEntries.count.formatted()) of \(cleanupEntries.count.formatted()) candidates"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Show More") {
                                        visibleLimit = min(
                                            visibleLimit + CleanupPresentation.pageSize,
                                            cleanupEntries.count
                                        )
                                    }
                                    .buttonStyle(.borderless)
                                    .reliefTooltip(
                                        "Show the next \(CleanupPresentation.pageSize) cleanup candidates."
                                    )
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 38)
                                .background(.bar)
                            }
                        }
                    }
                }
            }
        }
        .background(ReliefTheme.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Cleanup")
        .onChange(of: model.currentScanMetadata?.id) {
            visibleLimit = CleanupPresentation.pageSize
        }
    }

    private var cleanupEntries: [FileEntry] {
        model.cleanupEntries
    }

    private var visibleCleanupEntries: [FileEntry] {
        Array(cleanupEntries.prefix(visibleLimit))
    }

    private func isSuggested(_ entry: FileEntry, now: Date) -> Bool {
        let old = entry.modifiedAt.map { now.timeIntervalSince($0) > 180 * 86_400 } ?? false
        let disposableDeveloperPath = entry.path.contains("/DerivedData/")
            || entry.path.contains("/node_modules/")
        let oldDownload = entry.path.contains("/Downloads/")
            && (entry.modifiedAt.map { now.timeIntervalSince($0) > 30 * 86_400 } ?? false)
        return old || disposableDeveloperPath || oldDownload
    }

    private func reason(for entry: FileEntry, now: Date) -> String {
        if entry.path.contains("/DerivedData/") { return "Derived data" }
        if entry.path.contains("/node_modules/") { return "Dependency cache" }
        if entry.path.contains("/Downloads/") { return "Download" }
        if let modifiedAt = entry.modifiedAt, now.timeIntervalSince(modifiedAt) > 365 * 86_400 {
            return "Over a year old"
        }
        if let modifiedAt = entry.modifiedAt, now.timeIntervalSince(modifiedAt) > 180 * 86_400 {
            return "Over 6 months old"
        }
        return "Large file"
    }
}

private enum CleanupPresentation {
    static let pageSize = 100
}
