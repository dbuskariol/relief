import ReliefCore
import SwiftUI

struct DashboardView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        PageScaffold(
            title: "Dashboard",
            subtitle: "Storage pressure, recent scans, and the fastest opportunities to reclaim space",
            actions: {
                Button {
                    model.chooseAndScan()
                } label: {
                    Label("New Scan", systemImage: "viewfinder")
                }
                .buttonStyle(.borderedProminent)
            }
        ) {
            if !model.fullDiskAccessStatus.hasLikelyFullDiskAccess {
                SystemAccessNotice(
                    detail: "Startup-volume scans can otherwise miss protected Mail, Messages, Safari, and application data."
                ) {
                    model.showSettings(.permissions)
                }
            }

            if model.volumes.isEmpty {
                EmptyWorkspace(
                    symbol: "internaldrive",
                    title: "No volumes available",
                    message: "Relief could not read mounted-volume capacity."
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                    ForEach(model.volumes) { volume in
                        VolumeCard(volume: volume) {
                            model.startScan(url: volume.url)
                        }
                    }
                }
            }

            if let snapshot = model.currentScanMetadata {
                SectionHeader(title: "Current Scan", subtitle: snapshot.rootPath)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                    StatPanel(
                        title: "Scanned size",
                        value: ByteCountFormatter.relief.string(fromByteCount: snapshot.totalSize),
                        symbol: "square.3.layers.3d",
                        tint: .cyan
                    )
                    StatPanel(
                        title: "Files",
                        value: snapshot.fileCount.formatted(),
                        detail: "\(snapshot.duration.formatted(.number.precision(.fractionLength(1)))) second scan",
                        symbol: "doc.on.doc",
                        tint: .blue
                    )
                    StatPanel(
                        title: "Old large files",
                        value: model.staleLargeFiles.count.formatted(),
                        detail: ByteCountFormatter.relief.string(
                            fromByteCount: model.staleLargeFiles.reduce(0) { $0 + $1.effectiveSize }
                        ),
                        symbol: "clock.badge.exclamationmark",
                        tint: .orange
                    )
                    StatPanel(
                        title: "Duplicate groups",
                        value: model.duplicateGroups.count.formatted(),
                        detail: model.duplicateGroups.isEmpty ? "Run duplicate analysis" : ByteCountFormatter.relief.string(
                            fromByteCount: model.duplicateGroups.reduce(0) { $0 + $1.reclaimableSize }
                        ),
                        symbol: "doc.on.doc.fill",
                        tint: .purple
                    )
                }

                ReliefCard {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "sparkles")
                            .font(.title2)
                            .foregroundStyle(.mint)
                            .frame(width: 40, height: 40)
                            .background(.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Relief suggests reviewing \(model.staleLargeFiles.count.formatted()) older large files")
                                .font(.headline)
                            Text("These files are at least 100 MB and have not changed for six months. Relief never removes them without a cleanup rule or your confirmation.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Review") {
                            model.selectedSection = .cleanup
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                EmptyWorkspace(
                    symbol: "square.3.layers.3d",
                    title: "See exactly where your storage went",
                    message: "Scan any folder, drive, or your whole startup volume. Relief stores a local snapshot so you can return to it instantly.",
                    actionTitle: "Choose a Folder or Volume…",
                    action: model.chooseAndScan
                )
            }

            SectionHeader(title: "Saved Scans")
            if model.summaries.isEmpty {
                ReliefCard {
                    Text("Completed scans appear here and remain browsable even when an external disk is disconnected.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ReliefCard {
                    VStack(spacing: 0) {
                        ForEach(model.summaries.prefix(6)) { summary in
                            SavedScanRow(summary: summary)
                            if summary.id != model.summaries.prefix(6).last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct VolumeCard: View {
    var volume: VolumeSummary
    var scan: () -> Void

    var body: some View {
        ReliefCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: volume.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                        .foregroundStyle(volume.usedFraction > 0.9 ? Color.orange : Color.accentColor)
                    Text(volume.name)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    StateBadge(
                        text: volume.isInternal ? "Internal" : "External",
                        color: volume.isInternal ? .blue : .purple
                    )
                }
                SizeBar(
                    value: volume.used,
                    total: volume.total,
                    color: volume.usedFraction > 0.9 ? .orange : .accentColor
                )
                HStack {
                    Text("\(ByteCountFormatter.relief.string(fromByteCount: volume.available)) free")
                    Spacer()
                    Text("\(Int(volume.usedFraction * 100))% used")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Button("Scan Volume", action: scan)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }
}

private struct SavedScanRow: View {
    @Environment(ReliefAppModel.self) private var model
    var summary: ScanSummary

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: summary.availability == .ready ? "square.3.layers.3d" : "exclamationmark.triangle.fill")
                .foregroundStyle(summary.availability == .ready ? Color.cyan : Color.orange)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.displayName)
                    .font(.subheadline.weight(.medium))
                Text(summary.rootPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(
                    summary.availability == .ready
                        ? ByteCountFormatter.relief.string(fromByteCount: summary.totalSize)
                        : "Rescan required"
                )
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                Text(
                    summary.availability == .ready
                        ? summary.finishedAt.formatted(.relative(presentation: .named))
                        : "\(ByteCountFormatter.relief.string(fromByteCount: summary.storageBytes)) saved"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(summary.availability == .ready ? "Open" : "New Scan") {
                if summary.availability == .ready {
                    model.openSnapshot(id: summary.id)
                } else {
                    model.chooseAndScan()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 9)
        .contextMenu {
            if summary.availability == .ready {
                Button("Open Scan") { model.openSnapshot(id: summary.id) }
            }
            Button("Delete Saved Scan", role: .destructive) { model.deleteSnapshot(id: summary.id) }
        }
    }
}
