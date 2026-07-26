import ReliefCore
import SwiftUI

struct CleanupView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Cleanup")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                    Text("Select reviewed files, then move them to Trash with one recoverable action")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !model.cleanupSelection.isEmpty {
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
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            Divider()

            if model.selectedSnapshot == nil {
                EmptyWorkspace(
                    symbol: "eraser.line.dashed",
                    title: "No scan open",
                    message: "Cleanup starts from a scan so Relief can verify size and modification time again before moving anything.",
                    actionTitle: "New Scan…",
                    action: model.chooseAndScan
                )
                .padding(24)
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
                            model.cleanupSelection = Set(suggestedEntries.map(\.id))
                        }
                        .disabled(suggestedEntries.isEmpty)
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
                        Table(cleanupEntries, selection: $model.cleanupSelection) {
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
                                Text(reason(for: entry))
                                    .foregroundStyle(reasonColor(for: entry))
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
                    }
                }
            }
        }
        .background(ReliefTheme.background)
    }

    private var cleanupEntries: [FileEntry] {
        model.cleanupEntries
    }

    private var suggestedEntries: [FileEntry] {
        cleanupEntries.filter { entry in
            let old = entry.modifiedAt.map { Date().timeIntervalSince($0) > 180 * 86_400 } ?? false
            let disposableDeveloperPath = entry.path.contains("/DerivedData/") || entry.path.contains("/node_modules/")
            let oldDownload = entry.path.contains("/Downloads/") && (entry.modifiedAt.map { Date().timeIntervalSince($0) > 30 * 86_400 } ?? false)
            return old || disposableDeveloperPath || oldDownload
        }
    }

    private func reason(for entry: FileEntry) -> String {
        if entry.path.contains("/DerivedData/") { return "Derived data" }
        if entry.path.contains("/node_modules/") { return "Dependency cache" }
        if entry.path.contains("/Downloads/") { return "Download" }
        if let modifiedAt = entry.modifiedAt, Date().timeIntervalSince(modifiedAt) > 365 * 86_400 {
            return "Over a year old"
        }
        if let modifiedAt = entry.modifiedAt, Date().timeIntervalSince(modifiedAt) > 180 * 86_400 {
            return "Over 6 months old"
        }
        return "Large file"
    }

    private func reasonColor(for entry: FileEntry) -> Color {
        suggestedEntries.contains(where: { $0.id == entry.id }) ? .orange : .secondary
    }
}
